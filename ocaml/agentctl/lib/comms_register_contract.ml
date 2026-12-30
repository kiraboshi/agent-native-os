(** Pure comms registration validation and audit contracts. *)

let shared_vhost_mode ~xmpp = match Json_util.string_opt "mode" xmpp with Some "shared-vhost" -> true | _ -> false
let config_path ~cell_dir ~shared_vhost ~shared_cfg = if shared_vhost then shared_cfg else Filename.concat (Filename.concat (Filename.concat cell_dir "comms") "prosody") "prosody.cfg.lua"
let missing_config_error ~shared_vhost = if shared_vhost then "shared-vhost config not rendered; run cell comms shared-vhost render first" else "comms not rendered yet; run cell comms start first"
let name_required_error = "--name required"
let usage_error ~message = Json_util.error "usage" message
let prosody_failed ~output = Json_util.error "comms_failed" ("prosodyctl register failed: " ^ String.trim output)
let budget_exceeded ~over ~accounts ~accounts_max ~bytes ~bytes_max = Json_util.error "budget_exceeded" (Printf.sprintf "shared-vhost budget exceeded (%s): accounts %d/%d, bytes %d/%d" (String.concat ", " over) accounts accounts_max bytes bytes_max)
let account_record ~name ~domain ~password = `Assoc [ ("jid", `String (name ^ "@" ^ domain)); ("password", `String password) ]
let audit_detail ~jid ~password = `Assoc [ ("jid", `String jid); ("password_sha256", `String (Digestif.SHA256.(to_hex (digest_string password)))) ]
let success_response ~jid = `Assoc [ ("ok", `Bool true); ("jid", `String jid) ]
let account_file_mode = 0o600
let prosody_timeout = 30.0
let account_create_action = "comms.account.create"
let register_exit_ok = 0
let register_exit_usage = 2
