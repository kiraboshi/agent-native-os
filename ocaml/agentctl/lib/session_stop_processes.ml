(** Pure session stop process-order and cleanup contracts. *)

let stop_order = [ "cua_browser"; "cua"; "chrome"; "wm"; "http"; "atspi"; "dbus"; "xvfb"; "netns" ]
let foreign_label ~name ~pid = Printf.sprintf "%s:%d" name pid
let socket_lock_path path = path ^ ".lock"
let socket_cleanup_paths ~cua_socket ~cua_browser_socket ~dbus_socket =
  [ cua_socket; socket_lock_path cua_socket; cua_browser_socket; socket_lock_path cua_browser_socket; dbus_socket; socket_lock_path dbus_socket ]
let should_unlink ~exists = exists
let cgroup_removed_event ~path = Session_audit_events.event "cgroup_removed" [ ("path", `String path) ]
let cgroup_remove_failed_event ~path ~error = Session_audit_events.event "cgroup_remove_failed" [ ("path", `String path); ("error", `String error) ]
let stopped_cgroup_record ~path = `Assoc [ ("enabled", `Bool false); ("reason", `String "removed on stop"); ("path", `String path) ]
let tmp_dir_removed = true
