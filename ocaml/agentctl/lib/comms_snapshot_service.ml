(** P2 real comms snapshot capture. *)

let rec_files root =
  let acc = ref [] in
  let rec walk p =
    if Sys.file_exists p && Sys.is_directory p then
      Array.iter (fun name -> walk (Filename.concat p name)) (Sys.readdir p)
    else if Sys.file_exists p then acc := p :: !acc
  in
  walk root;
  List.rev !acc

let timestamp () =
  let tm = Unix.localtime (Unix.gettimeofday ()) in
  Printf.sprintf "%04d%02d%02d-%02d%02d%02d" (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1) tm.Unix.tm_mday tm.Unix.tm_hour tm.Unix.tm_min tm.Unix.tm_sec

let run ~root ~cell_id =
  match State_store.read_cell root cell_id with
  | Error e -> Json_util.error "no_such_cell" e
  | Ok cell ->
      let cdir = State_store.cell_dir root cell_id in
      let ts = timestamp () in
      let record_ts = Json_util.now_iso () in
      let domain = Comms_service.domain_of_cell cell in
      let acct_path = Comms_service.account_path ~root cell_id in
      let accounts =
        match State_store.read_json acct_path with
        | Ok j -> Comms_snapshot_contract.accounts_from_json j
        | Error _ -> None
      in
      let data_root = Filename.concat (Filename.concat (Filename.concat cdir "comms") "prosody") "data" in
      let data_files = if Sys.file_exists data_root && Sys.is_directory data_root then Comms_snapshot_contract.data_files ~root:data_root ~files:(rec_files data_root) else [] in
      let snap = Comms_snapshot_contract.snapshot ~cell_id ~ts:record_ts ~domain ~accounts ~data_files in
      let out = Comms_snapshot_contract.snapshot_path ~cell_dir:cdir ~timestamp:ts in
      State_store.rec_mkdir (Filename.dirname out);
      State_store.atomic_write out snap;
      let rel = Comms_snapshot_contract.data_file_rel ~root:cdir ~path:out in
      ignore (Audit_store.append_cell root cell_id ~action:"comms.snapshot" ~detail:(`Assoc [ ("path", `String rel) ]));
      Comms_snapshot_contract.response ~cell_id ~snapshot:out ~accounts
