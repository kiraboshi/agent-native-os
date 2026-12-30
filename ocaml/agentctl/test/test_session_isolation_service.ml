let check b msg = if not b then failwith msg
let () =
  let data = `Assoc [("network_mode",`String "isolated");("sandbox",`Bool false)] in
  let a = Session_isolation_service.wrap ~data ~cmd:[ "true" ] in
  check (List.hd a = "bwrap") "isolated wrap";
  check (Session_isolation_service.check_sandbox ~data = Ok ()) "sandbox";
  print_endline "ok - session isolation service"
