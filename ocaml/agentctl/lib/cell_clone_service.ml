(** P2 cell clone service. *)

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

let clone ~root ~source_id ~target_spec ~_force =
  match State_store.read_cell root source_id with
  | Error e -> Error e
  | Ok source ->
      let status = Json_util.string_default "status" source "" in
      (match Cell_snapshot.clone_allowed ~source_status:status with
      | Error (code, msg) -> Error (code ^ ": " ^ msg)
      | Ok () ->
          let new_id = "c-" ^ Random_util.hex_bytes 4 in
          let sdir = State_store.cell_dir root source_id in
          let ndir = State_store.cell_dir root new_id in
          let ignore_names = Cell_snapshot_clone_contract.clone_ignore_patterns in
          let rec cp src dst =
            State_store.rec_mkdir dst;
            if Sys.is_directory src then
              Sys.readdir src |> Array.iter (fun n ->
                  if not (List.mem n ignore_names) then
                    let s = Filename.concat src n in
                    let d = Filename.concat dst n in
                    if Sys.is_directory s then cp s d else State_store.copy_file s d)
            else State_store.copy_file src dst
          in
          (try cp sdir ndir with exn -> rm_rf ndir; raise exn);
          let spec_text =
            match target_spec with
            | Some p -> (
                match State_store.read_file p with
                | Some t -> t
                | None -> rm_rf ndir; failwith ("agentctl cell: cannot read spec: " ^ p))
            | None -> Spec.default_toml
          in
          let cell = match State_store.read_cell root new_id with Ok c -> c | Error _ -> source in
          let spec = Spec.parse spec_text in
          let alloc_path = Filename.concat (Paths.runtime_of_root root) "controller/alloc.json" in
          let plan = Alloc_store.with_locked_registry alloc_path (fun r -> let taken = Alloc_store.registry_uids ~root r in let p = Alloc_store.allocate_plan r ~taken_uids:taken in (p, Alloc_store.record_cell r ~cell_id:new_id ~index:p.index ~created_at:(Json_util.now_iso ()))) in
          let updated = Cell_record.apply_spec ~cell_id:new_id ~euid:1000 ~egid:1000 cell spec plan in
          let updated = match updated with
            | `Assoc f ->
                let fields =
                  [
                    ("id", `String new_id); ("root", `String ndir); ("status", `String "created");
                    ("cloned_from", `String source_id); ("index", `Int plan.Alloc.index);
                    ("display_base", `Int plan.Alloc.display_base); ("port_base", `Int plan.Alloc.port_base);
                    ("ports", Cell_record.port_json plan);
                  ]
                in
                let f = List.filter (fun (k, _) -> not (List.mem k [ "id"; "root"; "status"; "cloned_from"; "index"; "display_base"; "port_base"; "ports" ])) f in
                let j = `Assoc (fields @ f) in
                let domain = new_id ^ ".cells.local" in
                let j = match j with
                  | `Assoc g ->
                      let xmpp = match List.assoc_opt "xmpp" g with Some (`Assoc x) -> x | _ -> [] in
                      let xmpp = ("domain", `String domain) :: ("c2s_port", `Int plan.Alloc.xmpp_c2s) :: ("muc_domain", `String ("conference." ^ domain)) :: List.remove_assoc "domain" (List.remove_assoc "c2s_port" (List.remove_assoc "muc_domain" xmpp)) in
                      let mb = match List.assoc_opt "msgboard" g with Some (`Assoc m) -> m | _ -> [] in
                      let mb = ("port", `Int plan.Alloc.msgboard) :: List.remove_assoc "port" mb in
                      `Assoc (("xmpp", `Assoc xmpp) :: ("msgboard", `Assoc mb) :: List.remove_assoc "xmpp" (List.remove_assoc "msgboard" g))
                  | _ -> j
                in
                j
            | _ -> updated
          in
          State_store.write_cell root new_id updated;
          List.iter (fun rel -> rm_rf (Filename.concat ndir rel)) [ "comms/msgboard/board-data"; "comms/msgboard/agent-tokens.json"; "comms/bridge.key"; "audit/cell.jsonl"; "comms/audit/comms.jsonl" ];
          let src_hash = match Audit.verify_chain (State_store.cell_audit_path root source_id) with `Assoc f -> (match List.assoc_opt "last_hash" f with Some (`String h) -> Some h | _ -> None) | _ -> None in
          ignore (Audit_store.append_cell root new_id ~action:Cell_snapshot_clone_contract.clone_audit_action ~detail:(Cell_snapshot_clone_contract.clone_audit_detail ~source:source_id ~source_hash:src_hash));
          Ok (Cell_snapshot_clone_contract.clone_response ~new_id ~source_id))
