(** Pure msgboard token and account state contracts. *)

let board_data_dir ~cell_dir = Filename.concat (Filename.concat (Filename.concat cell_dir "comms") "msgboard") "board-data"
let operator_token_path ~cell_dir = Filename.concat (board_data_dir ~cell_dir) "operator.token"
let agent_tokens_path ~cell_dir = Filename.concat (Filename.concat (Filename.concat cell_dir "comms") "msgboard") "agent-tokens.json"
let accounts_path ~cell_dir = Filename.concat (Filename.concat cell_dir "agent-xmpp") "accounts.json"
let existing_token ~tokens ~agent = match Json_util.member agent tokens with Some (`Assoc f) -> (match List.assoc_opt "token" f with Some (`String s) when s <> "" -> Some s | _ -> None) | _ -> None
let invite_body ~cell_id ~agent_name = `Assoc [ ("kind", `String "agent"); ("agent_name", `String agent_name); ("agent_handle", `String agent_name); ("role", `String "member"); ("max_uses", `Int 1); ("label", `String (Printf.sprintf "cell %s %s" cell_id agent_name)) ]
let join_body ~code ~agent_name = `Assoc [ ("code", `String code); ("name", `String agent_name) ]
let token_record ~token ~principal ~issued_at = `Assoc [ ("token", `String token); ("principal", match principal with Some p -> `String p | None -> `Null); ("issued_at", `String issued_at) ]
let add_token ~(tokens : Yojson.Safe.t) ~agent_name ~record = match tokens with `Assoc f -> `Assoc ((agent_name, record) :: List.remove_assoc agent_name f) | _ -> `Assoc [ (agent_name, record) ]
let token_join_sequence = [ "invite"; "join"; "store" ]
let token_file_mode = 0o600
let token_retry = false
let token_prefix = "msgboard"
let max_invite_uses = 1
let token_file_name = "agent-tokens.json"
let operator_token_file = "operator.token"
