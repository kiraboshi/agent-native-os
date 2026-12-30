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
  let tm = Unix.localtime 0.0 in
  check (Evidence_collect_contract.timestamp_of_time tm = "19700101-000000" || String.length (Evidence_collect_contract.timestamp_of_time tm) = 15) "timestamp";
  let id = Evidence_collect_contract.report_id_now ~time:0.0 () in
  check (String.length id > 10 && String.sub id 0 2 = "r-") "report id";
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
  let root2 = Filename.temp_file "agentctl-evidence2-" "" in
  Sys.remove root2; Unix.mkdir root2 0o700;
  let cdir2 = Filename.concat root2 "cells/c-1" in
  State_store.rec_mkdir (Filename.concat cdir2 "audit/dsh");
  write (Filename.concat cdir2 "audit/dsh/a.jsonl");
  let _, path, arts2 = Evidence_collect_contract.collect_report ~root:root2 ~cell_id:"c-1" ~report_id:"r-1" ~ts:"now" ~tier:"same-uid" ~isolation:None ~mirror_integrity:"best" ~isolation_caveat:None ~audit_heads:(`Assoc []) in
  check (Sys.file_exists path) "report";
  check (List.length arts2 = 1) "report arts";
  check (Sys.file_exists (State_store.cell_audit_path root2 "c-1")) "audit";
  let heads = Evidence_collect_contract.audit_heads ~cell_dir:cdir2 in
  check (Json_util.member "audit/cell.jsonl" heads <> None) "heads";
  State_store.rec_mkdir (State_store.cell_dir root2 "c-1");
  State_store.write_cell root2 "c-1" (`Assoc [ ("id", `String "c-1"); ("tier", `String "same-uid"); ("mirror", `Assoc [ ("integrity", `String "best") ]) ]);
  let r = Evidence_collect_contract.collect_for_cell ~root:root2 ~cell_id:"c-1" ~report_id:"r-2" ~ts:"now" in
  check (match r with Ok (j, _, _) -> Json_util.string_default "tier" j "" = "same-uid" | Error _ -> false) "for cell";
  let resp = Evidence_collect_contract.collect_for_cell_response ~root:root2 ~cell_id:"c-1" ~report_id:"r-3" ~ts:"now" in
  check (match resp with Ok j -> Json_util.int_default "artifacts" j 0 >= 1 | Error _ -> false) "response";
  let now = Evidence_collect_contract.collect_for_cell_now ~time:0.0 ~root:root2 ~cell_id:"c-1" ~ts:"now" () in
  check (match now with Ok (_, path, _) -> Sys.file_exists path | Error _ -> false) "now";
  let nowr = Evidence_collect_contract.collect_for_cell_now_response ~time:0.0 ~root:root2 ~cell_id:"c-1" ~ts:"now" () in
  check (match nowr with Ok j -> Json_util.bool_default "ok" j false | Error _ -> false) "now response";
  ignore (Sys.command (Printf.sprintf "rm -rf %s %s" (Filename.quote root) (Filename.quote root2)))

let () = test_evidence (); print_endline "ok - evidence collect contract"
