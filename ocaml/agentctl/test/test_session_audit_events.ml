let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_events () =
  let e = Session_audit_events.session_created ~id:"s" ~display:98 ~cdp_port:9225 ~http_port:18765 in
  check (Session_audit_events.event_name e = "session_created") "name";
  let x = Session_audit_events.xvfb_started ~pid:1 ~display:":98" ~screen:"1280x800x24" ~xauthority:"/x" in
  check (Json_util.int_default "pid" x 0 = 1) "pid";
  let e = Session_audit_events.exec ~cmd:[ "sh"; "-c"; "x" ] ~sandbox:true ~network_mode:(Some "isolated") in
  check (Json_util.bool_default "sandbox" e false) "exec";
  check (Json_util.string_default "session" (Session_audit_events.session_destroyed ~session:"s" ~archived_audit:None) "" = "s") "destroy"

let () = test_events (); print_endline "ok - session audit events"
