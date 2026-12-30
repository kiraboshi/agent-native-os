let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_snapshot () =
  check (Comms_snapshot_contract.evidence_dir ~cell_dir:"/c" = "/c/evidence/comms") "dir";
  check (Comms_snapshot_contract.snapshot_name ~timestamp:"2026" = "snapshot-2026.json") "name";
  check (Comms_snapshot_contract.snapshot_path ~cell_dir:"/c" ~timestamp:"2026" = "/c/evidence/comms/snapshot-2026.json") "path";
  check (Comms_snapshot_contract.accounts_from_json (`Assoc [ ("b", `Int 1); ("a", `Int 2) ]) = Some [ "a"; "b" ]) "accounts";
  let r = Comms_snapshot_contract.response ~cell_id:"c" ~snapshot:"/s" ~accounts:(Some [ "a" ]) in
  check (Json_util.string_default "snapshot" r "" = "/s") "response";
  check (Comms_snapshot_contract.snapshot_max_data_files = 200) "limit"

let () = test_snapshot (); print_endline "ok - comms snapshot contract"
