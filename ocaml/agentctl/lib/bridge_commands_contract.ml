(** Pure bridge and mirror command contracts. *)

let bridge_subcommands = [ "start"; "listen"; "drain"; "status" ]
let bridge_default_sub = "listen"
let bridge_error = "agentctl cell bridge: start|listen|drain|status"
let bridge_start_requires_cell = "agentctl cell bridge start: cell id required"
let bridge_added_response ~ok ~cell_id = `Assoc [ ("ok", `Bool ok); ("cell", `String cell_id); ("bridge", `String "added") ]
let bridge_spawn_response ~cell_id ~pid = `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("pid", `Int pid) ]
let bridge_argv ~python ~bridge_script ~cell_root ~cell_id ~socket = [ python; bridge_script; "--cell-root"; cell_root; "--cell-id"; cell_id; "--socket"; socket ]
let mirror_subcommands = [ "status"; "listen" ]
let mirror_default_sub = "status"
let mirror_error = "agentctl cell mirror: status|listen"
let mirror_status_response ~cell_id ~integrity ~spool_records ~lag ~quarantined ~spool_dir ~parent_ok ~parent_records ~parent_last_hash ~parent_reason = `Assoc [ ("cell", `String cell_id); ("integrity", `String integrity); ("spool_records", `Int spool_records); ("lag", `Int lag); ("quarantined", `Bool quarantined); ("spool_dir", `String spool_dir); ("parent_mirror", `Assoc [ ("ok", `Bool parent_ok); ("records", `Int parent_records); ("last_hash", match parent_last_hash with Some h -> `String h | None -> `Null); ("reason", match parent_reason with Some r -> `String r | None -> `Null) ]) ]
let mirror_audit_broken ~response = match response with `Assoc f -> `Assoc (("audit_broken", `Bool true) :: f) | _ -> response
let bridge_log_name = "bridge.log"
let bridge_pid_name = "bridge.pid"
let bridge_script_name = "cell_bridge.py"
let bridge_add_command = "add"
let bridge_add_name = "bridge"
let bridge_socket_flag = "--socket"
let bridge_cell_root_flag = "--cell-root"
let bridge_cell_id_flag = "--cell-id"
let mirror_spool_name = "spool"
let mirror_status_default = "status"
let mirror_parent_field = "parent_mirror"
let mirror_audit_broken_field = "audit_broken"
