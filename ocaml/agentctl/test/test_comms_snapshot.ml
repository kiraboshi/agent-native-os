let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_snapshot () =
  let s = Comms_snapshot.snapshot ~cell_id:"c-1" ~ts:"now" ~domain:"d" ~accounts:(Some [ "b"; "a" ]) ~data_files:[ "x"; "y" ] in
  check (match Json_util.member "accounts" s with Some (`List [ `String "a"; `String "b" ]) -> true | _ -> false) "accounts";
  check (String.length (Comms_snapshot.snapshot_path ~cell_dir:"/c" ~timestamp:"2026") > 0) "path";
  check (Json_util.bool_default "ok" (Comms_snapshot.snapshot_response ~cell_id:"c" ~path:"/p" ~accounts:None) false) "response";
  let h = Comms_snapshot.audit_heads ~main:(Comms_snapshot.audit_head ~head:(Some "h") ~ok:true ~records:2) ~comms:None in
  check (match h with `Assoc f -> List.mem_assoc "audit/cell.jsonl" f | _ -> false) "heads"

let () = test_snapshot (); print_endline "ok - comms snapshot"
