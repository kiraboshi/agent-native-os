let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_throttle () =
  check (not (Mirror_throttle.throttled ~records:1 ~bytes:1)) "ok";
  check (Mirror_throttle.throttled ~records:10001 ~bytes:1) "records";
  check (Mirror_throttle.throttled ~records:1 ~bytes:(256 * 1024 * 1024 + 1)) "bytes";
  let s = Mirror_throttle.state ~records:10001 ~bytes:1 in
  check (Json_util.bool_default "throttled" s false) "state";
  check (Mirror_throttle.lag_from_sequences [ 2; 4 ] = 2) "lag";
  check (Mirror_throttle.max_records = 10000) "max"

let () = test_throttle (); print_endline "ok - mirror throttle"
