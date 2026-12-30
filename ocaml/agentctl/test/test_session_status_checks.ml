let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_checks () =
  check (Session_status_checks.network_isolated ~network_mode:"isolated" ~netns_pid:(Some 1) ~ns_exists:true) "isolated";
  check (Session_status_checks.atspi_bus ~dbus_stdout:"boolean true") "atspi";
  check (Session_status_checks.foreground_input ~xprop_stdout:"ACTIVE_WINDOW") "fg";
  check (Session_status_checks.network_interfaces ~nsenter_stdout:"2: eth0@if3: <UP>" = [ "eth0" ]) "iface";
  check (Session_status_checks.cgroup_members ~procs_text:"1 2 3" = 3) "members";
  check (Session_status_checks.service_child_uids_ok ~expected_uid:100 ~pids:[ ("chrome", 100); ("netns", 0) ]) "uids";
  check (Session_status_checks.cdp_version_browser ~json:(`Assoc [ ("Browser", `String "Chrome") ]) = "Chrome") "browser"

let () = test_checks (); print_endline "ok - session status checks"
