let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_audit () =
  check (Cell_audit_contract.main_chain_path ~cell_dir:"/c" = "/c/audit/cell.jsonl") "main";
  check (Cell_audit_contract.comms_chain_path ~cell_dir:"/c" = "/c/comms/audit/comms.jsonl") "comms";
  check (Cell_audit_contract.all_ok ~chains:[ ("a", `Assoc [ ("ok", `Bool true) ]) ]) "ok";
  check (not (Cell_audit_contract.all_ok ~chains:[ ("a", `Assoc [ ("ok", `Bool false) ]) ])) "bad";
  let q = Cell_audit_contract.quarantine_update ~cell:(`Assoc [ ("status", `String "active") ]) in
  check (Json_util.string_default "status" q "" = "QUARANTINED") "quarantine";
  check (Cell_audit_contract.audit_ok_exit = 0) "exit"

let () = test_audit (); print_endline "ok - cell audit contract"
