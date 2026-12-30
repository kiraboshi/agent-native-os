let check b msg = if not b then failwith msg
let () =
  let cell = `Assoc [("tier",`String "same-uid");("root",`String "/tmp/c");("network",`Assoc [("policy",`String "loopback-only")])] in
  let a = Cell_isolation_service.wrap ~cell_id:"c-1" ~cell [ "echo"; "hi" ] in
  check (a = [ "echo"; "hi" ] || List.hd a = "bwrap") "wrap";
  let egress_cell = `Assoc [ ("id", `String "c-egress"); ("tier", `String "same-uid"); ("root", `String "/tmp/c"); ("network", `Assoc [ ("policy", `String "loopback-only"); ("egress", `List [ `String "1.1.1.1 tcp 443" ]); ("egress_state", `String "degraded-no-egress") ]) ] in
  check (not (Cell_isolation_service.egress_ready ~cell:egress_cell)) "degraded egress not ready";
  print_endline "ok - cell isolation service"
