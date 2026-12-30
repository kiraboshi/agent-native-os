let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_dsh_start () =
  check (List.length (Dsh_start_contract.dsh_argv ~binary:"b" ~profile:"p" ~port:1) = 6) "argv";
  check (Dsh_start_contract.start_port ~isolated:true ~dsh_web:9 = 3110) "port";
  check (Json_util.member "error" (Dsh_start_contract.port_in_use_error ~port:1) <> None) "error";
  check (Json_util.bool_default "ok" (Dsh_start_contract.start_response ~pid:(Some 1) ~port:2) false) "response";
  check (Dsh_start_contract.default_timeout = 30) "timeout";
  check (Dsh_start_contract.pid_from_text "42" = Some 42) "pid"

let () = test_dsh_start (); print_endline "ok - dsh start contract"
