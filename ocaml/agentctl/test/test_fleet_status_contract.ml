let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_fleet_status () =
  check (Fleet_status_contract.status_state ~status:"active" ~audit_verified:(Some false) ~mirror_lag:0 ~memory_pressure:0 ~oom_kill:0 = "QUARANTINED") "quarantine";
  check (Fleet_status_contract.status_state ~status:"active" ~audit_verified:None ~mirror_lag:0 ~memory_pressure:26 ~oom_kill:0 = "DEGRADED") "degraded";
  let r = Fleet_status_contract.response ~cells:[ `Assoc [] ] in
  check (Json_util.int_default "count" r 0 = 1) "response";
  check (Fleet_status_contract.fleet_mirror_lag_threshold = 1000) "threshold";
  check (Fleet_status_contract.fleet_watch_default_interval = 2.0) "interval"

let () = test_fleet_status (); print_endline "ok - fleet status contract"
