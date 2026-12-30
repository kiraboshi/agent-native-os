let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_evidence () =
  check (Evidence_collect_contract.report_id ~timestamp:"2026" ~suffix:"ab" = "r-2026-ab") "id";
  check (Evidence_collect_contract.report_path ~cell_dir:"/c" ~report_id:"r" = "/c/evidence/r/report.json") "path";
  check (Evidence_collect_contract.collect_action = "cell.evidence.collect") "action";
  let r = Evidence_collect_contract.response ~cell_id:"c" ~report_id:"r" ~report:"/p" ~artifacts:2 in
  check (Json_util.int_default "artifacts" r 0 = 2) "response";
  check (Evidence_collect_contract.collect_subcommand = "collect") "sub";
  check (Evidence_collect_contract.report_json_name = "report.json") "json"

let () = test_evidence (); print_endline "ok - evidence collect contract"
