let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_teardown () =
  check (Session_teardown.stop_status ~foreign:[] = Ok "stopped") "stop";
  let r, code = Session_teardown.stop_result ~session_id:"s" ~foreign:[ "chrome:1" ] in
  check (code = 1) "foreign code";
  check (Json_util.string_default "status" r "" = "stopped") "status";
  let d = Session_teardown.stopped_data (`Assoc [ ("status", `String "running"); ("x", `Int 1) ]) in
  check (Json_util.string_default "status" d "" = "stopped") "data";
  check (String.length (Session_teardown.stop_foreign_warning ~session_id:"s" ~foreign:[ "a" ]) > 10) "warning"

let () = test_teardown (); print_endline "ok - session teardown"
