let check b msg = if not b then failwith msg
let () =
  let cell = `Assoc [("tier",`String "same-uid");("root",`String "/tmp/c");("network",`Assoc [("policy",`String "loopback-only")])] in
  let a = Cell_isolation_service.wrap ~cell_id:"c-1" ~cell [ "echo"; "hi" ] in
  check (a = [ "echo"; "hi" ] || List.hd a = "bwrap") "wrap";
  print_endline "ok - cell isolation service"
