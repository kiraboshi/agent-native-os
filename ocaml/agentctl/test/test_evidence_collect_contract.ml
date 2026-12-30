let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_evidence () =
  check (Evidence_collect_contract.report_id ~timestamp:"2026" ~suffix:"ab" = "r-2026-ab") "id";
  check (Evidence_collect_contract.report_path ~cell_dir:"/c" ~report_id:"r" = "/c/evidence/r/report.json") "path";
  check (Evidence_collect_contract.collect_action = "cell.evidence.collect") "action";
  let r = Evidence_collect_contract.response ~cell_id:"c" ~report_id:"r" ~report:"/p" ~artifacts:2 in
  check (Json_util.int_default "artifacts" r 0 = 2) "response";
  check (Evidence_collect_contract.collect_subcommand = "collect") "sub";
  check (Evidence_collect_contract.report_json_name = "report.json") "json";
  let root = Filename.temp_file "agentctl-evidence-" "" in
  Sys.remove root; Unix.mkdir root 0o700;
  let cdir = Filename.concat root "cells/c-1" in
  State_store.rec_mkdir (Filename.concat cdir "audit/dsh");
  State_store.rec_mkdir (Filename.concat cdir "evidence/comms");
  let write p = let oc = open_out p in output_string oc "x"; close_out oc in
  write (Filename.concat cdir "audit/dsh/a.jsonl");
  write (Filename.concat cdir "evidence/comms/s.json");
  let rels = Evidence_collect_contract.artifact_rel_paths ~cell_dir:cdir in
  check (List.mem "audit/dsh/a.jsonl" rels) "dsh";
  check (List.mem "comms/s.json" rels) "comms";
  let out = Filename.concat root "out" in
  let arts = Evidence_collect_contract.collect_artifacts ~cell_dir:cdir ~out_dir:out in
  check (List.length arts = 2) "collected";
  let a = List.hd arts in
  check (Json_util.int_default "bytes" a 0 = 1) "bytes";
  check (String.length (Json_util.string_default "sha256" a "") = 64) "sha";
  check (Sys.file_exists (Filename.concat out "audit/dsh/a.jsonl")) "copied";
  ignore (Sys.command (Printf.sprintf "rm -rf %s" (Filename.quote root)))

let () = test_evidence (); print_endline "ok - evidence collect contract"
