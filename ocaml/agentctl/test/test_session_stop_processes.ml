let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_stop () =
  check (Session_stop_processes.stop_order = [ "cua_browser"; "cua"; "chrome"; "wm"; "http"; "atspi"; "dbus"; "xvfb"; "netns" ]) "order";
  check (Session_stop_processes.foreign_label ~name:"xvfb" ~pid:2 = "xvfb:2") "label";
  check (List.length (Session_stop_processes.socket_cleanup_paths ~cua_socket:"/a" ~cua_browser_socket:"/b" ~dbus_socket:"/c") = 6) "paths";
  let c = Session_stop_processes.stopped_cgroup_record ~path:"/cg" in
  check (not (Json_util.bool_default "enabled" c true)) "cgroup";
  check (Session_audit_events.event_name (Session_stop_processes.cgroup_removed_event ~path:"/cg") = "cgroup_removed") "event"

let () = test_stop (); print_endline "ok - session stop processes"
