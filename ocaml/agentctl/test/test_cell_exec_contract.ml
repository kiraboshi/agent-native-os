let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_exec () =
  check (Cell_exec_contract.split_after_double_dash [ "cell"; "--"; "echo"; "hi" ] = Some [ "echo"; "hi" ]) "split";
  check (Cell_exec_contract.command_from_cli ~api_command:false ~exec_cmd:[ "fallback" ] ~argv:[ "a"; "--"; "b" ] = [ "b" ]) "cli";
  let r = Cell_exec_contract.response ~rc:0 ~stdout:"x" ~stderr:"" in
  check (Json_util.bool_default "ok" r false) "response";
  check (Cell_exec_contract.exit_code 1 = 1) "exit";
  check (Cell_exec_contract.timeout = 120.0) "timeout"

let () = test_exec (); print_endline "ok - cell exec contract"
