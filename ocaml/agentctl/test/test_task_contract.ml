let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_task () =
  check (Task_contract.running_status "running") "running";
  check (Task_contract.running_status "starting") "starting";
  check (Task_contract.should_exit "stopped") "exit";
  check (Task_contract.status_after_poll ~status:"stopped" = Some 0) "poll";
  check (Task_contract.service_unit_name ~session:"s" = "agentos-task@s.service") "unit";
  check (Task_contract.sleep_interval = 1.0) "interval";
  check (List.length Task_contract.termination_signals = 2) "signals"

let () = test_task (); print_endline "ok - task contract"
