(** Pure DSH root-session and prompt-request contracts.

    These mirror the request-building and state decisions in the Python
    controller's [_dsh_ensure_session] and [_dsh_prompt]. They do not perform
    HTTP or write files; the host transport remains outside this module. *)

let default_mode = "queue"
let prompt_timeout = 30.0
let connect_timeout = 10.0
let workspace_dir_name = "workspace"
let request_id_prefix = "cell-"
let root_session_key = "root_session_id"

let root_session_id ~(cell : Yojson.Safe.t) =
  match Json_util.member "dsh" cell with
  | Some (`Assoc d) ->
      (match Json_util.string_opt root_session_key (`Assoc d) with
       | Some s when s <> "" -> Some s
       | _ -> None)
  | _ -> None

let existing_or_create ~(cell : Yojson.Safe.t) =
  match root_session_id ~cell with Some sid -> `Existing sid | None -> `Create

let workspace ~cell_dir = Filename.concat cell_dir workspace_dir_name

let session_create_request ~workspace =
  `Assoc [ ("request", `Assoc [ ("cwd", `String workspace) ]) ]

let session_id_of_value value =
  match Json_util.string_opt "sessionId" value with
  | Some s when s <> "" -> Ok s
  | _ -> Error "session/create returned no sessionId"

let set_root_session_id ~(cell : Yojson.Safe.t) ~session_id =
  let dsh =
    match Json_util.member "dsh" cell with
    | Some (`Assoc d) -> d
    | _ -> []
  in
  let dsh =
    (root_session_key, `String session_id)
    :: List.remove_assoc root_session_key dsh
  in
  let fields =
    match cell with
    | `Assoc f -> List.remove_assoc "dsh" f
    | _ -> []
  in
  `Assoc (fields @ [ ("dsh", `Assoc dsh) ])

let mode_or_default = function
  | Some m when m <> "" -> m
  | _ -> default_mode

let request_id ~suffix = request_id_prefix ^ suffix

let prompt_request ~request_id ~session_id ~mode ~text =
  `Assoc
    [
      ("request",
        `Assoc
          [
            ("requestId", `String request_id);
            ("sessionId", `String session_id);
            ("mode", `String mode);
            ("content",
              `List [ `Assoc [ ("type", `String "text"); ("text", `String text) ] ]);
          ]);
    ]

let prompt_result ~accepted ~session_id ~request_id =
  `Assoc
    [
      ("accepted", `Bool accepted);
      ("session_id", `String session_id);
      ("request_id", `String request_id);
    ]

let prompt_response ~cell_id ~accepted ~session_id ~request_id =
  `Assoc
    [
      ("ok", `Bool true);
      ("cell", `String cell_id);
      ("accepted", `Bool accepted);
      ("session_id", `String session_id);
      ("request_id", `String request_id);
    ]

let session_response ~cell_id ~session_id =
  `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("session_id", `String session_id) ]

let prompt_audit ~session_id ~request_id ~accepted =
  `Assoc
    [
      ("session_id", `String session_id);
      ("request_id", `String request_id);
      ("accepted", `Bool accepted);
    ]

let session_audit ~session_id = `Assoc [ ("session_id", `String session_id) ]

let prompt_missing =
  Json_util.error "prompt_missing" "cell dsh prompt needs --text <prompt>"

let prompt_failed message = Json_util.error "dsh_prompt_failed" message
let session_failed message = Json_util.error "dsh_session_failed" message
