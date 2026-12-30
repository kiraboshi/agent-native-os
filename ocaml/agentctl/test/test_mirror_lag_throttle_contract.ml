let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_throttle () =
  check (Mirror_lag_throttle_contract.throttled ~records:10001 ~bytes:0) "throttle";
  check (not (Mirror_lag_throttle_contract.throttled ~records:1 ~bytes:1)) "ok";
  check (Mirror_lag_throttle_contract.max_records = 10000) "max";
  check (Json_util.bool_default "throttled" (Mirror_lag_throttle_contract.lag_state ~records:1 ~bytes:1) false = false) "state";
  check (Mirror_lag_throttle_contract.mirror_lag_action = "mirror.lag") "action"

let () = test_throttle (); print_endline "ok - mirror lag throttle contract"
