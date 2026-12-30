let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_teardown () =
  check (Session_teardown_contracts.stop_exit ~foreign:false = 0) "exit";
  check (Session_teardown_contracts.stop_exit ~foreign:true = 1) "foreign";
  let s = Session_teardown_contracts.stopped_fields ~stopped_at:"now" in
  check (Json_util.string_default "status" s "" = "stopped") "status";
  check (Session_teardown_contracts.destroy_should_archive ~audit_exists:true) "archive";
  check (String.length (Session_teardown_contracts.stop_foreign_message ~session:"s" ~foreign:[ "a"; "b" ]) > 0) "message";
  check (Session_teardown_contracts.destroy_exit = 0) "destroy"

let () = test_teardown (); print_endline "ok - session teardown contracts"
