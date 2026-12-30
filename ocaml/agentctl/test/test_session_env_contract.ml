let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_env () =
  let e = Session_env_contract.minimal_env ~lang:"C" ~lc_all:"C" in
  check (List.assoc "PATH" e = "/usr/bin:/bin") "path";
  let env = Session_env_contract.session_env ~service_account:true ~base_env:[ ("LANG", "C") ] ~display:":98" ~xauthority:"/x" ~home:"/h" ~dbus_socket:"/d" ~tmp_dir:"/t" ~atspi:true ~toolchain:None ~environment:[ ("A", "1") ] in
  check (List.assoc "DISPLAY" env = ":98" && List.assoc "A" env = "1") "env";
  let cmd = Session_env_contract.child_cmd ~network_mode:"isolated" ~netns_pid:(Some 5) ~service_creds:(Some (100, 100)) ~sandbox:true ~bwrap_args:[ "--x" ] ~cmd:[ "echo" ] in
  check (List.hd cmd = "nsenter") "net";
  check (List.assoc "QT_ACCESSIBILITY" env = "1") "atspi";
  check (Session_env_contract.netns_pid ~network_mode:"host" ~netns_pid:(Some 5) ~alive:true = None) "host"

let () = test_env (); print_endline "ok - session env contract"
