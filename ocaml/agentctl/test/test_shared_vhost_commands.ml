let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_shared_commands () =
  let s = Shared_vhost_commands.status_response ~config:"/c" ~cells:[ "c" ] ~count:1 ~accounting:[] ~budgets:[] in
  check (Json_util.int_default "count" s 0 = 1) "status";
  check (Json_util.bool_default "already_running" Shared_vhost_commands.already_running_response false) "running";
  check (Json_util.int_default "pid" (Shared_vhost_commands.start_response ~pid:3 ~config:"/c") 0 = 3) "start";
  check (Shared_vhost_commands.check_exit ~ok:false = 1) "exit";
  check (Shared_vhost_commands.valid_sub "render") "sub";
  check (not (Shared_vhost_commands.valid_sub "x")) "bad";
  check (Shared_vhost_commands.pid_file ~shared_dir:"/s" = "/s/prosody.pid") "pid"

let () = test_shared_commands (); print_endline "ok - shared vhost commands"
