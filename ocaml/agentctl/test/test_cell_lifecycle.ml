let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_lifecycle () =
  check (Cell_lifecycle.provision_action ~check:false ~apply:false ~uninstall:false = "check") "default";
  check (Cell_lifecycle.provision_action ~check:false ~apply:true ~uninstall:false = "apply") "apply";
  let p = Cell_lifecycle.provision_result ~cell_id:"c-1" ~action:"check" ~rc:0 ~stdout:"ok" ~stderr:"" in
  check (Json_util.bool_default "check" p false) "result";
  check (Cell_lifecycle.provisioned_status ~current:"created" ~rc:0 = "provisioned") "status";
  let c = `Assoc [ ("id", `String "c-1"); ("status", `String "active"); ("tier", `String "same-uid"); ("mirror", `Assoc [ ("integrity", `String "best-effort") ]); ("audit", `Assoc [ ("verified", `Bool false) ]) ] in
  let row = Cell_lifecycle.fleet_row ~cell:c ~health:(`Assoc [ ("mirror_lag", `Int 0) ]) in
  check (Json_util.string_default "status" row "" = "QUARANTINED") "quarantine";
  check (Json_util.int_default "count" (Cell_lifecycle.fleet_view [ row ]) 0 = 1) "fleet"

let () = test_lifecycle (); print_endline "ok - cell lifecycle"
