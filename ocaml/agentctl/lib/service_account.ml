(** Pure service-account and host management response contracts. *)

let service_check_response ~name ~uid ~gid ~stage_dir =
  `Assoc
    [
      ("ok", `Bool true);
      ("service_account", `String name);
      ("uid", `Int uid);
      ("gid", `Int gid);
      ("stage_dir", `String stage_dir);
      ("note", `String "setpriv drops to this UID/GID with --clear-groups --no-new-privs; the controller must already be running with permission to switch (root)");
    ]

let needs_root_message ~name = Printf.sprintf "NEEDS_ROOT: service account %s requires root" name

let service_check_error ~needs_root =
  if needs_root then 3 else 1

let valid_host_id id =
  String.length id > 0 && String.length id <= 24
  && String.for_all (fun c -> (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c = '-' || c = '_') id

let valid_network_policy = function "isolated" | "host" | "egress" -> true | _ -> false

let host_already_exists ~id = Printf.sprintf "agentctl host: host %s already exists (use --force)" id
let host_required_id_error = "agentctl host: --id is required for create/show"
let host_invalid_id_error = "agentctl host: id must be short (<=24 chars, alnum/-/_) so the CUA socket path stays under SUN_LEN"
let host_invalid_policy_error = "agentctl host: --network-policy must be isolated, host or egress"
let host_no_such_host ~id = Printf.sprintf "agentctl host: no such host: %s" id
