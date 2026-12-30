let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_shared_cmd () =
  check (Shared_vhost_command_contract.shared_xmpp_dir ~runtime:"/r" = "/r/xmpp-shared") "dir";
  check (Shared_vhost_command_contract.pid_file ~runtime:"/r" = "/r/xmpp-shared/prosody.pid") "pid";
  check (Shared_vhost_command_contract.subcommands = [ "status"; "render"; "check"; "start"; "stop" ]) "subs";
  check (List.length (Shared_vhost_command_contract.start_argv ~prosody:"p" ~config:"/c") = 4) "argv";
  check (Json_util.bool_default "ok" (Shared_vhost_command_contract.start_response ~pid:1 ~config:"/c") false) "start";
  check (Json_util.bool_default "stopped" (Shared_vhost_command_contract.stop_response) false) "stop"

let () = test_shared_cmd (); print_endline "ok - shared vhost command contract"
