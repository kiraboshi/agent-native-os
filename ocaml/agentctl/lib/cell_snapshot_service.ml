(** P2 cell snapshot creation with audit and retention. *)

let rec copy_dir src dst =
  State_store.rec_mkdir dst;
  if Sys.is_directory src then
    Sys.readdir src |> Array.iter (fun name ->
        if name <> "." && name <> ".." then
          let s = Filename.concat src name in
          let d = Filename.concat dst name in
          if Sys.is_directory s then copy_dir s d else State_store.copy_file s d)
  else State_store.copy_file src dst

let rec rm_rf p = if Sys.file_exists p then if Sys.is_directory p then (Sys.readdir p |> Array.iter (fun n -> rm_rf (Filename.concat p n)); Unix.rmdir p) else Unix.unlink p

let snapshot ~root ~cell_id ~force =
  match State_store.read_cell root cell_id with
  | Error e -> Error e
  | Ok cell ->
      let cdir = State_store.cell_dir root cell_id in
      let audit = Cell_audit.cell_verify_chain (State_store.cell_audit_path root cell_id) in
      let audit_ok = Json_util.bool_default "ok" audit false in
      let spool = Filename.concat (Filename.concat cdir "mirror") "spool" in
      let records = if Sys.file_exists spool && Sys.is_directory spool then Sys.readdir spool |> Array.to_list |> List.filter (fun n -> Filename.check_suffix n ".json") else [] in
      let bytes = List.fold_left (fun acc n -> acc + (try (Unix.stat (Filename.concat spool n)).st_size with _ -> 0)) 0 records in
      let mirror_throttled = Mirror_lag_state.throttled ~records:(List.length records) ~bytes in
      (if mirror_throttled then
         ignore (Audit_store.append_cell root cell_id ~action:"mirror.lag" ~detail:(Mirror_lag_state.state ~records:(List.length records) ~bytes)));
      (match Cell_snapshot.snapshot_allowed ~audit_ok ~mirror_throttled ~force with
      | Error (code, msg) -> Error (code ^ ": " ^ msg)
      | Ok () ->
          let tm = Unix.localtime (Unix.gettimeofday ()) in
          let ts = Printf.sprintf "%04d%02d%02d-%02d%02d%02d" (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1) tm.Unix.tm_mday tm.Unix.tm_hour tm.Unix.tm_min tm.Unix.tm_sec in
          let suffix = String.sub (Digest.to_hex (Digest.string (Printf.sprintf "%s:%f" cell_id (Unix.gettimeofday ())))) 0 4 in
          let sid = Cell_snapshot.snapshot_id ~timestamp:ts ~suffix in
          let dst = Cell_snapshot_clone_contract.snapshot_dir ~cell_dir:cdir ~sid in
          State_store.rec_mkdir dst;
          let subdirs = Cell_snapshot_clone_contract.snapshot_subdirs in
          let copied = List.fold_left (fun n sub ->
              let src = Filename.concat cdir sub in
              if Sys.file_exists src && Sys.is_directory src then (copy_dir src (Filename.concat dst sub); n + 1) else n) 0 subdirs in
          let meta = Cell_snapshot.snapshot_meta ~snapshot_id:sid ~cell_id ~ts ~audit_ok ~audit_head:(Json_util.string_opt "last_hash" audit) ~subdirs:copied in
          State_store.atomic_write ~mode:0o600 (Cell_snapshot_clone_contract.snapshot_meta_path ~cell_dir:cdir ~sid) meta;
          ignore (Audit_store.append_cell root cell_id ~action:Cell_snapshot_clone_contract.snapshot_action ~detail:(Cell_snapshot_clone_contract.snapshot_audit ~sid ~audit_ok));
          let snaps = Filename.concat cdir "snapshots" in
          let dirs = if Sys.file_exists snaps then Sys.readdir snaps |> Array.to_list |> List.filter (fun n -> Sys.file_exists (Filename.concat snaps n) && Sys.is_directory (Filename.concat snaps n)) |> List.sort String.compare else [] in
          let keep = Json_util.int_default "snapshot_retention" (match Json_util.member "lifecycle" cell with Some l -> l | None -> `Assoc []) 3 in
          let kept = Cell_snapshot.retention_keep ~snapshots:dirs ~keep in
          List.iter (fun d -> if not (List.mem d kept) then rm_rf (Filename.concat snaps d)) dirs;
          Ok (Cell_snapshot.snapshot_response ~cell_id ~snapshot_id:sid ~path:dst))
