let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_snapshot_response () =
  check (Comms_snapshot_response.evidence_dir ~cell_dir:"/c" = "/c/evidence/comms") "dir";
  check (Comms_snapshot_response.snapshot_path ~cell_dir:"/c" ~timestamp:"2026" = "/c/evidence/comms/snapshot-2026.json") "path";
  check (Comms_snapshot_response.accounts_file ~cell_dir:"/c" = "/c/agent-xmpp/accounts.json") "acct";
  let s = Comms_snapshot_response.snapshot ~cell_id:"c" ~timestamp:"now" ~domain:"d" ~accounts:(Some [ "a" ]) ~data_files:[ "x" ] in
  check (Json_util.string_default "domain" s "" = "d") "snapshot";
  let r = Comms_snapshot_response.response ~cell_id:"c" ~snapshot:"/s" ~accounts:(Some [ "a" ]) in
  check (Json_util.string_default "cell" r "" = "c") "response";
  check (Comms_snapshot_response.snapshot_file_name ~timestamp:"2026" = "snapshot-2026.json") "file";
  check (Comms_snapshot_response.data_file_limit = 200) "limit"

let () = test_snapshot_response (); print_endline "ok - comms snapshot response"
