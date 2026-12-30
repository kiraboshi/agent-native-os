let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_start_stop () =
  check (Json_util.string_default "status" (Cell_start_stop_contract.start_response ~cell_id:"c") "" = "active") "start";
  check (Json_util.string_default "status" (Cell_start_stop_contract.stop_response ~cell_id:"c") "" = "stopped") "stop";
  check (Cell_start_stop_contract.start_steps = [ "quota"; "profile"; "comms"; "quota_proxy"; "dsh" ]) "steps";
  check (Cell_start_stop_contract.stop_order = [ "dsh"; "comms"; "quota" ]) "order";
  check (Cell_start_stop_contract.start_sets_last_activity) "activity";
  check (Cell_start_stop_contract.stop_sets_status) "status"

let () = test_start_stop (); print_endline "ok - cell start stop contract"
