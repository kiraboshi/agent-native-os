let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_snapshot () =
  check (Cell_snapshot.snapshot_allowed ~audit_ok:false ~mirror_throttled:false ~force:false <> Ok ()) "audit";
  check (Cell_snapshot.snapshot_allowed ~audit_ok:true ~mirror_throttled:true ~force:false <> Ok ()) "lag";
  check (Cell_snapshot.snapshot_allowed ~audit_ok:false ~mirror_throttled:false ~force:true = Ok ()) "force";
  check (Cell_snapshot.retention_keep ~snapshots:[ "a"; "b"; "c" ] ~keep:2 = [ "b"; "c" ]) "retention";
  check (Cell_snapshot.clone_allowed ~source_status:"active" <> Ok ()) "clone active";
  let m = Cell_snapshot.snapshot_meta ~snapshot_id:"s-1" ~cell_id:"c-1" ~ts:"now" ~audit_ok:true ~audit_head:(Some "h") ~subdirs:5 in
  check (Json_util.int_default "subdirs" m 0 = 5) "meta"

let () = test_snapshot (); print_endline "ok - cell snapshot"
