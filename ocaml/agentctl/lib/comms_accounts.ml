(** Pure comms account registration and shared-vhost contracts. *)

let jid ~name ~domain = name ^ "@" ^ domain
let password_hash password = Digestif.SHA256.(to_hex (digest_string password))

let account_record ~name ~domain ~password =
  `Assoc [ ("jid", `String (jid ~name ~domain)); ("password", `String password) ]

let accounts_update ~existing ~name ~domain ~password =
  let fields = match existing with `Assoc f -> List.remove_assoc name f | _ -> [] in
  `Assoc ((name, account_record ~name ~domain ~password) :: fields)

let register_response ~jid = `Assoc [ ("ok", `Bool true); ("jid", `String jid) ]

let audit_detail ~jid ~password = `Assoc [ ("jid", `String jid); ("password_sha256", `String (password_hash password)) ]

let shared_vhost_budget ~accounts ~accounts_max ~bytes ~bytes_max =
  let over = [] @ (if accounts_max > 0 && accounts > accounts_max then [ "accounts" ] else []) @ (if bytes_max > 0 && bytes > bytes_max then [ "bytes" ] else []) in
  (over = [], over)

let shared_vhost_at_cap ~accounts ~accounts_max = accounts_max > 0 && accounts >= accounts_max

let shared_vhost_over_error ~over ~accounts ~accounts_max ~bytes ~bytes_max =
  Printf.sprintf "shared-vhost budget exceeded (%s): accounts %d/%d, bytes %d/%d" (String.concat ", " over) accounts accounts_max bytes bytes_max

let register_usage_error = "agentctl: --name required"
let register_bad_state_config = "shared-vhost config not rendered; run cell comms shared-vhost render first"
let register_bad_state_comms = "comms not rendered yet; run cell comms start first"
