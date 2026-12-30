let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_health () =
  check (Cell_health_contract.parse_pressure "some avg10=12.50 avg60=1.00" = 12.5) "pressure";
  check (Cell_health_contract.parse_oom_kill "oom_kill 3" = 3) "oom";
  check (Cell_health_contract.parse_mirror_lag [ "1.json"; "2.json" ] = 0) "lag";
  let h = Cell_health_contract.health ~pressure:0.0 ~oom_kill:0 ~mirror_lag:0 ~cgroup_available:false ~shared_budget:None in
  check (Json_util.int_default "mirror_lag" h 0 = 0) "health";
  check (Cell_health_contract.mirror_lag_threshold = 1000) "threshold"

let () = test_health (); print_endline "ok - cell health contract"
