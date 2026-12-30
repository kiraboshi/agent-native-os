(** Pure token-leak revocation and operator-rotation contracts. *)

let token_cred_id token = if String.length token > 4 && String.sub token 0 4 = "fbt_" then match String.index_opt token '.' with Some i -> Some (String.sub token 4 (i - 4)) | None -> None else None
let revoke_path cred = "/v1/tokens/" ^ cred
let revoke_audit ~agent ~cred = `Assoc [ ("agent", `String agent); ("cred_id", `String cred) ]
let revoke_failed_audit ~agent ~error = `Assoc [ ("agent", `String agent); ("error", `String error) ]
let reissue_audit = `Assoc [ ("kind", `String "operator_token") ]
let rotate_argv ~msgboard_argv ~data_dir = msgboard_argv @ [ "rotate-operator-token"; "--data-dir"; data_dir ]
let revoked_tokens ~tokens ~leaked_creds = List.filter_map (fun (name, record) -> match Json_util.string_opt "token" record with Some tok -> (match token_cred_id tok with Some c when List.mem c leaked_creds -> Some (name, c) | _ -> None) | None -> None) (match tokens with `Assoc f -> f | _ -> [])
let remove_revoked ~tokens ~names = match tokens with `Assoc f -> `Assoc (List.filter (fun (n, _) -> not (List.mem n names)) f) | _ -> tokens
let rotate_timeout = 60.0
let reissue_action = "comms.token_reissue"
let revoke_action = "comms.token_revoke"
let revoke_failed_action = "comms.token_revoke_failed"
let operator_token_kind = "operator_token"
let token_file_mode = 0o600
