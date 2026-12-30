let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_tail () =
  check (Audit_tail_contract.effective_n None = 20) "n";
  check (Audit_tail_contract.path_for ~central:true ~host_audit_path:"/h" ~session_audit_path:"/s" = "/h") "path";
  check (Audit_tail_contract.verify_exit ~ok:false = 1) "exit";
  check (Audit_tail_contract.agent_matches ~agent:"a" ~agent_id:"a" ~actor:"b") "match";
  check (Audit_tail_contract.tail_if_exists ~path:"/missing" ~n:None ~agent:None = []) "missing"

let () = test_tail (); print_endline "ok - audit tail contract"
