(** Pure DSH session/prompt state contracts. *)

let request_id ~suffix = "cell-" ^ suffix

let prompt_request ~request_id ~session_id ~mode ~text =
  `Assoc [ ("request", `Assoc [ ("requestId", `String request_id); ("sessionId", `String session_id); ("mode", `String mode); ("content", `List [ `Assoc [ ("type", `String "text"); ("text", `String text) ] ]) ]) ]

let prompt_result ~accepted ~session_id ~request_id =
  `Assoc [ ("accepted", `Bool accepted); ("session_id", `String session_id); ("request_id", `String request_id) ]

let prompt_response ~cell_id ~accepted ~session_id ~request_id =
  `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("accepted", `Bool accepted); ("session_id", `String session_id); ("request_id", `String request_id) ]

let session_response ~cell_id ~session_id = `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("session_id", `String session_id) ]

let prompt_audit ~session_id ~request_id ~accepted = `Assoc [ ("session_id", `String session_id); ("request_id", `String request_id); ("accepted", `Bool accepted) ]
let session_audit ~session_id = `Assoc [ ("session_id", `String session_id) ]

let root_session_update ~(cell : Yojson.Safe.t) ~session_id =
  let dsh = match Json_util.member "dsh" cell with Some (`Assoc f) -> f | _ -> [] in
  `Assoc ((match cell with `Assoc f -> List.remove_assoc "dsh" f | _ -> []) @ [ ("dsh", `Assoc (("root_session_id", `String session_id) :: List.remove_assoc "root_session_id" dsh)) ])

let prompt_missing = Json_util.error "prompt_missing" "cell dsh prompt needs --text <prompt>"
let prompt_failed message = Json_util.error "dsh_prompt_failed" message
let session_failed message = Json_util.error "dsh_session_failed" message
let root_session_id ~(cell : Yojson.Safe.t) = match Json_util.member "dsh" cell with Some d -> Json_util.string_opt "root_session_id" d | None -> None
