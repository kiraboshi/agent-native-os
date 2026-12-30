let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_list () =
  let r = Cell_list_contract.list_row (`Assoc [ ("id", `String "c"); ("status", `String "active") ]) in
  check (Json_util.string_default "id" r "" = "c") "row";
  check (Cell_list_contract.status_state ~status:"active" ~audit_verified:(Some false) ~mirror_lag:0 ~any_live:true ~memory_pressure:0 ~oom_kill:0 ~shared_budget_ok:true = "QUARANTINED") "quarantine";
  check (Cell_list_contract.status_state ~status:"active" ~audit_verified:None ~mirror_lag:0 ~any_live:false ~memory_pressure:0 ~oom_kill:0 ~shared_budget_ok:true = "DEGRADED") "degraded";
  check (Cell_list_contract.mirror_lag_quarantine = 1000) "threshold";
  check (Cell_list_contract.destroy_keeps_evidence) "evidence";
  let d = Cell_list_contract.destroy_response ~cell_id:"c" in
  check (Json_util.bool_default "evidence_kept" d false) "destroy"

let () = test_list (); print_endline "ok - cell list contract"
