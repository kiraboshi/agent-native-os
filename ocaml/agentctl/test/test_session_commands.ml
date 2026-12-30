let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_commands () =
  check (match Session_commands.parse_cua_args "{}" with Ok _ -> true | _ -> false) "json object";
  check (match Session_commands.parse_cua_args "[]" with Error _ -> true | _ -> false) "json array";
  check (Session_commands.cua_exit ~exit_code:0 ~refusal:false = 0) "cua ok";
  check (Session_commands.cua_exit ~exit_code:0 ~refusal:true = 1) "cua refusal";
  check (match Session_commands.exec_requires_running ~session_id:"s" ~status:"stopped" with Error _ -> true | _ -> false) "stopped";
  check (Session_commands.exec_requires_command [] <> Ok []) "cmd";
  check (Session_commands.exec_timeout ~timeout:"30" ~stderr:"x" = "xtimeout after 30s") "timeout";
  check (Json_util.int_default "exit" (Session_commands.exec_response ~session_id:"s" ~exit_code:1 ~stdout:"" ~stderr:"" ~sandbox:true ~network_mode:(Some "isolated")) 0 = 1) "response";
  check (Session_commands.task_should_exit "stopped") "task"

let () = test_commands (); print_endline "ok - session commands"
