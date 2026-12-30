let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_report () =
  check (Cell_evidence_report.report_id ~timestamp:"2026" ~random_suffix:"ab" = "r-2026-ab") "id";
  check (Cell_evidence_report.evidence_dir ~cell_dir:"/c" ~report_id:"r" = "/c/evidence/r") "dir";
  check (Cell_evidence_report.report_path ~cell_dir:"/c" ~report_id:"r" = "/c/evidence/r/report.json") "path";
  let r = Cell_evidence_report.report ~report_id:"r" ~cell_id:"c" ~timestamp:"now" ~tier:"same-uid" ~isolation:None ~mirror_integrity:"best" ~isolation_caveat:None ~audit_heads:(`Assoc []) ~artifacts:[] in
  check (Json_util.string_default "report_id" r "" = "r") "report";
  let o = Cell_evidence_report.response ~cell_id:"c" ~report_id:"r" ~report:"/r" ~artifact_count:2 in
  check (Json_util.int_default "artifacts" o 0 = 2) "response";
  check (Json_util.int_default "artifacts" (Cell_evidence_report.audit_detail ~report_id:"r" ~artifact_count:1) 0 = 1) "audit"

let () = test_report (); print_endline "ok - cell evidence report"
