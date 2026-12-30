(** Pure host create defaults and permission contracts. *)

let display_base = function Some n -> n | None -> 200
let port_base = function Some n -> n | None -> 20000
let network_policy value = match value with Some v when String.trim v <> "" -> v | _ -> "isolated"
let valid_network_policy = function "isolated" | "host" | "egress" -> true | _ -> false
let lock_suffix = ".lock"
let lock_name ~host_id = "." ^ host_id ^ lock_suffix
let state_mode ~service_account = if service_account <> None then 0o640 else 0o644
let root_mode ~service_account = if service_account <> None then 0o750 else 0o755
let requires_service_root = function Some _ -> true | None -> false
let account_state ~service_account = match service_account with Some a -> `String a | None -> `Null
let host_state ~host_id ~created_at ~root ~runtime ~service_account ~display_base ~port_base ~network_policy ~stage_dir =
  `Assoc
    [
      ("id", `String host_id); ("created_at", `String created_at); ("root", `String root); ("runtime", `String runtime);
      ("service_account", account_state ~service_account); ("display_base", `Int display_base); ("port_base", `Int port_base);
      ("network_policy", `String network_policy); ("stage_dir", `String stage_dir);
    ]
