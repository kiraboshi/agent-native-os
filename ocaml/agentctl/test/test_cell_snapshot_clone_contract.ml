let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_snapshot () =
  check (Cell_snapshot_clone_contract.snapshot_id ~timestamp:"2026" ~suffix:"ab" = "s-2026-ab") "id";
  check (Cell_snapshot_clone_contract.snapshots_dir ~cell_dir:"/c" = "/c/snapshots") "dir";
  check (Cell_snapshot_clone_contract.snapshot_meta_path ~cell_dir:"/c" ~sid:"s" = "/c/snapshots/s/snapshot.json") "meta";
  let r = Cell_snapshot_clone_contract.snapshot_response ~cell_id:"c" ~sid:"s" ~path:"/p" in
  check (Json_util.string_default "snapshot_id" r "" = "s") "response";
  check (Cell_snapshot_clone_contract.snapshot_subdirs = [ "dsh-home"; "workspace"; "agent-xmpp"; "comms"; "budget" ]) "subdirs";
  check (Cell_snapshot_clone_contract.snapshot_retention_default = 3) "retention";
  check (Cell_snapshot_clone_contract.clone_ignore_patterns = [ "run"; "snapshots" ]) "ignore"

let () = test_snapshot (); print_endline "ok - cell snapshot clone contract"
