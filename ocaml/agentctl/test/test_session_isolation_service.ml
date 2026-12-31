let check b msg = if not b then failwith msg
let () =
  let data = `Assoc [("id",`String "s-1");("network_mode",`String "isolated");("sandbox",`Bool false)] in
  let a = Session_isolation_service.wrap ~session_dir:"/tmp/s" ~data ~cmd:[ "true" ] in
  check (a = [ "true" ]) "isolated non-sandbox is plain cmd (Python child_cmd parity)";
  let data_sb = `Assoc [("id",`String "s-1");("network_mode",`String "host");("sandbox",`Bool true)] in
  let b = Session_isolation_service.wrap ~session_dir:"/tmp/s" ~data:data_sb ~cmd:[ "true" ] in
  check (List.hd b = "bwrap") "sandbox wraps bwrap";
  check (Session_isolation_service.check_sandbox ~data = Ok ()) "sandbox";
  print_endline "ok - session isolation service"
