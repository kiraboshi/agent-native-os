let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_exec () =
  check (Json_util.bool_default "ok" (Cell_exec_result_contract.response ~ok:true ~rc:0 ~stdout:"o" ~stderr:"" ) false) "response";
  check (Cell_exec_result_contract.exec_timeout = 120.0) "timeout";
  check (Cell_exec_result_contract.exec_missing_code = "exec_missing") "code";
  check (Cell_exec_result_contract.exec_action = "cell.exec") "action";
  check (Cell_exec_result_contract.exec_ok_exit = 0) "exit"

let () = test_exec (); print_endline "ok - cell exec result contract"
