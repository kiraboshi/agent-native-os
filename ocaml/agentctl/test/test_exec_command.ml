let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_exec_command () =
  check (Exec_command.strip_separator [ "--"; "echo"; "x" ] = [ "echo"; "x" ]) "strip";
  check (Exec_command.ok_exit 124 = 1) "exit";
  let r = Exec_command.response ~session:"s" ~exit:0 ~stdout:"o" ~stderr:"" ~sandbox:true ~network_mode:(Some "isolated") in
  check (Json_util.bool_default "ok" r false) "response";
  check (String.length (Exec_command.timeout_stderr ~timeout:"3.0") > 0) "timeout";
  check (Exec_command.normalize_network_mode (Some "") = None) "normalize"

let () = test_exec_command (); print_endline "ok - exec command"
