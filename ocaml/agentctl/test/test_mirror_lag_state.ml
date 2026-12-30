let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_lag () =
  check (Mirror_lag_state.max_records = 10_000) "records";
  check (Mirror_lag_state.throttled ~records:10_001 ~bytes:0) "throttle";
  check (not (Mirror_lag_state.throttled ~records:1 ~bytes:1)) "ok";
  let s = Mirror_lag_state.state ~records:2 ~bytes:3 in
  check (Json_util.int_default "records" s 0 = 2) "state";
  check (Mirror_lag_state.spool_dir ~cell_dir:"/c" = "/c/mirror/spool") "spool";
  check (Mirror_lag_state.is_json_name "a.json") "json";
  check (not (Mirror_lag_state.is_json_name "a.txt")) "txt"

let () = test_lag (); print_endline "ok - mirror lag state"
