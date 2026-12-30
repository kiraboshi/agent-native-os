let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_evidence () =
  check (Cell_evidence.report_id ~timestamp:"20260101-000000" ~suffix:"abcd" = "r-20260101-000000-abcd") "id";
  let a = Cell_evidence.artifact ~path:"cell.json" ~sha256:"abc" ~bytes:2 in
  check (Json_util.int_default "bytes" a 0 = 2) "artifact";
  let r = Cell_evidence.report ~report_id:"r" ~cell_id:"c" ~ts:"now" ~tier:"same-uid" ~isolation:None ~mirror_integrity:"best-effort" ~isolation_caveat:None ~audit_heads:(`Assoc []) ~artifacts:[ a ] in
  check (Json_util.string_default "mirror_integrity" r "" = "best-effort") "report";
  let resp = Cell_evidence.collect_response ~cell_id:"c" ~report_id:"r" ~report:"/r" ~artifacts:1 in
  check (Json_util.bool_default "ok" resp false) "response";
  check (List.length Cell_evidence.artifact_names = 3) "names"

let () = test_evidence (); print_endline "ok - cell evidence"
