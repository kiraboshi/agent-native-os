(** State-only cell creation and removal (no process/privilege setup). *)

let now_iso () = "1970-01-01T00:00:00Z"

let new_cell_id () =
  let n = Random.bits () land 0xffffffff in
  Printf.sprintf "c-%08x" n

let mkdirs root cid =
  let cdir = State_store.cell_dir root cid in
  List.iter (fun p -> State_store.rec_mkdir (Filename.concat cdir p))
    [
      "runtime/sessions"; "runtime/controller"; "dsh-home/profiles";
      "dsh-home/skills"; "workspace/.dsh/agents/roles";
      "workspace/.dsh/agents/instances"; "agent-xmpp";
      "comms/prosody/data"; "comms/msgboard/board-data";
      "comms/audit"; "comms/bridge"; "budget"; "mirror/spool"; "evidence";
    ];
  cdir

let create ~root ~euid ~egid (spec : Spec.spec) =
  let errs = Spec.validate spec in
  if errs <> [] then Error (`Spec_invalid errs)
  else
    let alloc_path = Filename.concat (Filename.concat root "runtime") "controller/alloc.json" in
    let cell_id = new_cell_id () in
    let result =
      try
        let plan =
          Alloc_store.with_locked_registry alloc_path (fun r ->
              let taken = Alloc_store.registry_uids ~root r in
              let p = Alloc_store.allocate_plan r ~taken_uids:taken in
              let created_at = now_iso () in
              (p, Alloc_store.record_cell r ~cell_id ~index:p.index ~created_at))
        in
        let cdir = mkdirs root cell_id in
        let cell = Cell_record.make ~cell_id ~root:cdir ~created_at:(now_iso ()) ~euid ~egid spec plan in
        State_store.write_cell root cell_id cell;
        ignore (Audit_store.append_cell root cell_id ~action:"cell.create" ~detail:(`Assoc [ ("tier", `String spec.account_tier); ("index", `Int plan.index); ("domain", `String (cell_id ^ ".cells.local")); ("spec_digest", match Json_util.member "spec_digest" cell with Some v -> v | None -> `String "") ]));
        Ok cell
      with Failure e -> Error (`Alloc_exhausted e)
    in
    result

let destroy ~root ~cell_id ~confirm ~yes =
  match State_store.read_cell root cell_id with
  | Error e -> Error (`No_cell e)
  | Ok _ -> (
      match Cell_commands.destroy_confirmation ~cell_id ~confirm ~yes with
      | Error e -> Error (`Confirm e)
      | Ok () ->
          let cdir = State_store.cell_dir root cell_id in
          let archive = Filename.concat (Filename.concat root "runtime") "audit/archive" in
          State_store.rec_mkdir archive;
          let copy_chain p =
            if Sys.file_exists p then
              let dst = Filename.concat archive (Printf.sprintf "cell-%s-%s" cell_id (Filename.basename p)) in
              State_store.copy_file p dst
          in
          copy_chain (State_store.cell_audit_path root cell_id);
          let rec rm p = if Sys.file_exists p then if Sys.is_directory p then (Sys.readdir p |> Array.iter (fun n -> rm (Filename.concat p n)); Unix.rmdir p) else Unix.unlink p in
          rm cdir;
          let alloc_path = Filename.concat (Filename.concat root "runtime") "controller/alloc.json" in
          ignore (Alloc_store.with_locked_registry alloc_path (fun r -> ((), Alloc_store.remove_cell r ~cell_id)));
          Ok (Cell_commands.destroy_response ~cell_id))
