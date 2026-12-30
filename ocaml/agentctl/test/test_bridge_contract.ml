let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_bridge () =
  check (Bridge_contract.health_path "/r" = "/r/cells/bridge-health.json") "health";
  check (Bridge_contract.socket_path "/r" = "/r/cells/bridge.sock") "socket";
  let h = Bridge_contract.health_update ~now:10.0 ~gap_timeout:5.0 ~last_hb:[ ("c", 0.0) ] in
  check (Json_util.member "cells" h <> None) "update";
  let r = Bridge_contract.listen_response ~received:2 in
  check (Json_util.int_default "received" r 0 = 2) "listen";
  check (Bridge_contract.max_datagram_bytes = 1048576) "bytes";
  check (Bridge_contract.default_subcommand = "listen") "sub"

let () = test_bridge (); print_endline "ok - bridge contract"
