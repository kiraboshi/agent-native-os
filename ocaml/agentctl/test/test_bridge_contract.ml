let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_bridge () =
  check (Bridge_contract.health_path "/r" = "/r/cells/bridge-health.json") "health";
  check (Bridge_contract.socket_path "/r" = "/r/cells/bridge.sock") "socket";
  let h = Bridge_contract.health_update ~now:10.0 ~gap_timeout:5.0 ~last_hb:[ ("c", 0.0) ] in
  check (Json_util.member "cells" h <> None) "update";
  let c = Option.get (Json_util.member "c" (Option.get (Json_util.member "cells" h))) in
  check (Json_util.bool_default "gap" c false) "update gap";
  let h2 = Bridge_contract.health_update ~now:10.1234 ~gap_timeout:5.0 ~last_hb:[ ("c", 0.0) ] in
  let c2 = Option.get (Json_util.member "c" (Option.get (Json_util.member "cells" h2))) in
  check (match Json_util.member "age_seconds" c2 with Some (`Float f) -> abs_float (f -. 10.123) < 0.0001 | _ -> false) "round3";
  let data = `Assoc [ ("updated_at", `Float 1.0); ("cells", `Assoc [ ("c", `Assoc [ ("last_heartbeat", `Float 0.0); ("extra", `Bool true) ]) ]) ] in
  let st = Bridge_contract.status_response ~data ~now:10.0 ~gap_timeout:2.0 in
  check (Json_util.member "updated_at" st <> None) "preserve";
  let cells = Option.get (Json_util.member "cells" st) in
  let c = Option.get (Json_util.member "c" cells) in
  check (Json_util.bool_default "extra" c false) "extra";
  check (Json_util.bool_default "gap" c false) "gap";
  let root = Filename.temp_file "agentctl-bridge-health-" "" in
  Sys.remove root;
  Unix.mkdir root 0o700;
  let runtime = Filename.concat root "runtime" in
  ignore (Bridge_contract.write_health ~runtime ~now:10.0 ~gap_timeout:2.0 ~last_hb:[ ("c", 0.0) ]);
  let from_file = Bridge_contract.status_from_file ~runtime ~now:10.0 in
  let fc = Option.get (Json_util.member "c" (Option.get (Json_util.member "cells" from_file))) in
  check (Json_util.bool_default "gap" fc false) "file gap";
  ignore (Sys.command (Printf.sprintf "rm -rf %s" (Filename.quote root)));
  let r = Bridge_contract.listen_response ~received:2 in
  check (Json_util.int_default "received" r 0 = 2) "listen";
  check (Bridge_contract.max_datagram_bytes = 1048576) "bytes";
  check (Bridge_contract.default_subcommand = "listen") "sub"

let () = test_bridge (); print_endline "ok - bridge contract"
