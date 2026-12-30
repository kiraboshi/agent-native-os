let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_terminate () =
  check Terminate_contract.no_pid_ok "no pid";
  check (Terminate_contract.wait_success ~alive:false) "wait";
  check (Terminate_contract.signal_name Sys.sigterm = "SIGTERM") "term";
  check (Terminate_contract.process_label ~name:"chrome" ~pid:3 = "chrome:3") "label";
  check (Terminate_contract.already_gone ~alive:false) "gone";
  check (Terminate_contract.default_timeout = 8.0 && Terminate_contract.kill_wait_timeout = 3.0) "timeouts"

let () = test_terminate (); print_endline "ok - terminate contract"
