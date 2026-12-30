let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_task_exec () =
  check (Task_exec.task_should_exit ~status:"stopped") "exit";
  check (not (Task_exec.task_should_exit ~status:"running")) "running";
  check (Task_exec.exec_command [ "--"; "echo"; "x" ] = Ok [ "echo"; "x" ]) "strip";
  check (Task_exec.exec_command [] = Error "agentctl: exec requires a command after --") "missing";
  check (match Task_exec.exec_requires_running ~status:"created" with Error _ -> true | _ -> false) "gate";
  let r = Task_exec.exec_response ~session:"s" ~exit:0 ~stdout:"ok" ~stderr:"" ~sandbox:false ~network_mode:"isolated" in
  check (Json_util.bool_default "ok" r false) "response";
  check (Json_util.int_default "exit" (Task_exec.timeout_response ~session:"s" ~timeout:3.0 ~sandbox:false ~network_mode:"host") 0 = 124) "timeout"

let () = test_task_exec (); print_endline "ok - task exec"
