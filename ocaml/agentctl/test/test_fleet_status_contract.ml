let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_fleet () =
  check (Fleet_status_contract.fleet_path "/r" = "/r/cells/fleet.json") "path";
  let e = Fleet_status_contract.cell_entry ~cell_id:"c" ~tier:"same-uid" ~domain:"d" ~port_base:1 ~display_base:2 ~registered_at:"now" in
  let f = Fleet_status_contract.register_entry ~fleet:Fleet_status_contract.empty_fleet ~cell_id:"c" ~entry:e in
  check (Fleet_status_contract.register_cell_ids ~fleet:f = [ "c" ]) "register";
  check (Fleet_status_contract.status_state ~status:"active" ~audit_verified:(Some false) ~mirror_lag:0 ~memory_pressure_avg10:0 ~oom_kill:0 = "QUARANTINED") "quarantine";
  check (Fleet_status_contract.status_state ~status:"active" ~audit_verified:None ~mirror_lag:0 ~memory_pressure_avg10:30 ~oom_kill:0 = "DEGRADED") "degraded";
  let r = Fleet_status_contract.response ~cells:[] in
  check (Json_util.int_default "count" r 0 = 0) "response";
  check (Fleet_status_contract.quarantine_mirror_lag_threshold = 1000) "threshold"

let () = test_fleet (); print_endline "ok - fleet status contract"
