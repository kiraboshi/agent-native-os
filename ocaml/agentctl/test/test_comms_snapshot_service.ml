let check b msg = if not b then failwith msg

let with_root f =
  let d = Filename.temp_file "agentctl-comms-snapshot-" "" in
  Sys.remove d;
  Unix.mkdir d 0o700;
  let cleanup () = ignore (Sys.command (Printf.sprintf "rm -rf %s" (Filename.quote d))) in
  try let x = f d in cleanup (); x with e -> cleanup (); raise e

let () =
  with_root (fun root ->
      let spec = Spec.parse Spec.default_toml in
      match Cell_create.create ~root ~euid:1000 ~egid:1000 spec with
      | Error _ -> failwith "create"
      | Ok cell ->
          let cid = Json_util.string_default "id" cell "" in
          let cdir = State_store.cell_dir root cid in
          let acct = Filename.concat (Filename.concat cdir "agent-xmpp") "accounts.json" in
          State_store.rec_mkdir (Filename.dirname acct);
          let oc = open_out acct in output_string oc "{\"cell-lead\":{\"jid\":\"cell-lead@x\",\"password\":\"p\"}}\n"; close_out oc;
          let data = Filename.concat (Filename.concat (Filename.concat cdir "comms") "prosody") "data" in
          State_store.rec_mkdir data;
          let oc = open_out (Filename.concat data "accounts.dat") in output_string oc "x"; close_out oc;
          let r = Comms_snapshot_service.run ~root ~cell_id:cid in
          check (Json_util.bool_default "ok" r false) "ok";
          check (Sys.file_exists (Json_util.string_default "snapshot" r "")) "snapshot file";
          print_endline "ok - comms snapshot service")
