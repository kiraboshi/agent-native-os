(** P2 cell audit verification service. *)

let verify ~root ~cell_id =
  match State_store.read_cell root cell_id with
  | Error e -> Error e
  | Ok cell ->
      let cdir = State_store.cell_dir root cell_id in
      let main = Cell_audit.cell_verify_chain (Filename.concat (Filename.concat cdir "audit") "cell.jsonl") in
      let chains = ref [ ("audit/cell.jsonl", main) ] in
      let dsh_dir = Filename.concat (Filename.concat cdir "audit") "dsh" in
      if Sys.file_exists dsh_dir then
        Sys.readdir dsh_dir |> Array.to_list |> List.sort String.compare
        |> List.iter (fun name ->
               if Filename.check_suffix name ".jsonl" then
                 chains := !chains @ [ ("audit/dsh/" ^ name, Cell_audit.cell_verify_chain (Filename.concat dsh_dir name)) ]);
      let comms = Filename.concat (Filename.concat (Filename.concat cdir "comms") "audit") "comms.jsonl" in
      if Sys.file_exists comms then chains := !chains @ [ ("comms/audit/comms.jsonl", Cell_audit.cell_verify_chain comms) ];
      let out = Cell_audit.audit_view ~cell_id ~chains:!chains in
      let head_hash = Json_util.string_opt "head_hash" out in
      let updated = Cell_audit_commands.head_update ~cell ~head_hash in
      let ok = Json_util.bool_default "ok" out false in
      if ok then (
        if head_hash <> None then State_store.write_cell root cell_id updated;
        Ok (out, true))
      else (
        State_store.write_cell root cell_id (Cell_audit_commands.quarantine_update ~cell:updated ~head_hash);
        ignore (Audit_store.append_cell root cell_id ~action:"audit.broken" ~detail:(Cell_audit_commands.audit_broken_detail ~chains:!chains));
        Ok (out, false))
