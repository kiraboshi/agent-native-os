let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_quota () =
  let cell = `Assoc [ ("quota", `Assoc [ ("port", `Int 19331); ("tokens_per_hour", `Int 42) ]) ] in
  let j = Quota_evidence.quota_state ~cell_id:"c-1" ~cell ~ledger_path:"/tmp/quota.json" ~ledger_data:(Some (`Assoc [ ("tokens_used", `Int 3) ])) ~ledger_error:None in
  check (Json_util.int_default "port" j 0 = 19331) "port";
  check (Json_util.int_default "tokens_per_hour" j 0 = 42) "tokens";
  check (match Json_util.member "ledger_data" j with Some _ -> true | None -> false) "ledger";
  check (Json_util.int_default "tokens_used" (Quota_evidence.reset_ledger ~cell_id:"c-1" ~reset_at:"now") 0 = 0) "reset";
  check (Json_util.bool_default "reset" (Quota_evidence.quota_reset_response ~cell_id:"c-1") false) "response"

let test_evidence () =
  let cell = `Assoc [ ("tier", `String "same-uid"); ("mirror", `Assoc [ ("integrity", `String "best-effort") ]) ] in
  let a = Quota_evidence.artifact ~path:"cell.json" ~sha256:"abc" ~bytes:10 in
  let r = Quota_evidence.evidence_report ~report_id:"r-1" ~cell_id:"c-1" ~ts:"now" ~cell ~audit_heads:(`Assoc []) ~artifacts:[ a ] in
  check (Json_util.string_default "report_id" r "" = "r-1") "report";
  check (match Json_util.member "artifacts" r with Some (`List [ _ ]) -> true | _ -> false) "artifact count";
  let out = Quota_evidence.evidence_response ~cell_id:"c-1" ~report_id:"r-1" ~report:"/tmp/r" ~artifacts:1 in
  check (Json_util.bool_default "ok" out false) "ok"

let test_mirror () =
  let j = Quota_evidence.mirror_lag_state ~records:10001 ~bytes:1 in
  check (Json_util.bool_default "throttled" j false) "throttle";
  let j = Quota_evidence.mirror_lag_state ~records:1 ~bytes:1 in
  check (not (Json_util.bool_default "throttled" j true)) "ok"

let () =
  List.iter (fun (name, f) -> try f (); print_endline ("ok - " ^ name) with e -> Printf.eprintf "FAIL - %s: %s\n" name (Printexc.to_string e); exit 1)
    [ ("quota", test_quota); ("evidence", test_evidence); ("mirror throttle", test_mirror) ]
