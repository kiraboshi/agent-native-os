(** Pure DSH root-session state and token contracts. *)

let root_session_id cell = match Json_util.member "dsh" cell with Some (`Assoc d) -> Json_util.string_opt "root_session_id" (`Assoc d) | _ -> None
let set_root_session_id ~(cell : Yojson.Safe.t) ~session_id =
  let dsh = match Json_util.member "dsh" cell with Some (`Assoc d) -> d | _ -> [] in
  let dsh = ("root_session_id", `String session_id) :: List.remove_assoc "root_session_id" dsh in
  `Assoc ((match cell with `Assoc f -> List.remove_assoc "dsh" f | _ -> []) @ [ ("dsh", `Assoc dsh) ])
let session_create_request ~workspace = `Assoc [ ("request", `Assoc [ ("cwd", `String workspace) ]) ]
let session_id_of_value value = match Json_util.string_opt "sessionId" value with Some s when s <> "" -> Ok s | _ -> Error "session/create returned no sessionId"
let token_text ~path = State_store.read_file path
let token_missing = "no DSH launch token (is the cell DSH running? see run/dsh.log)"
let token_file_mode = 0o600
let token_source_logs = [ "dsh.log"; "supervisor.log" ]
let token_latest_wins = true
let root_session_or_error cell = match root_session_id cell with Some s when s <> "" -> Ok s | _ -> Error "missing root session"
