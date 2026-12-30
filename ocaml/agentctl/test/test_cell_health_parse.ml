let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_parse () =
  check (Cell_health_parse.parse_memory_pressure "some avg10=12.50 avg60=1.0\n" = 12.5) "pressure";
  check (Cell_health_parse.parse_oom_kill "oom 0\noom_kill 3\n" = 3) "oom";
  check (Cell_health_parse.degraded ~memory_pressure:26.0 ~oom_kill:0 ~live:true ~shared_ok:true) "degraded";
  check (Cell_health_parse.state ~stored:"active" ~audit_verified_false:false ~mirror_lag:1001 ~degraded:false = "QUARANTINED") "quarantine";
  check (Cell_health_parse.state ~stored:"active" ~audit_verified_false:false ~mirror_lag:0 ~degraded:true = "DEGRADED") "degraded state";
  check (Json_util.bool_default "cgroup_available" (Cell_health_parse.health ~memory_pressure:0.0 ~oom_kill:0 ~mirror_lag:0 ~cgroup_available:true ~shared_budget:None) false) "json"

let () = test_parse (); print_endline "ok - cell health parse"
