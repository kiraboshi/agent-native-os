let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-comms-config-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  let cid="c-1" in
  State_store.rec_mkdir (State_store.cell_dir root cid);
  State_store.write_cell root cid (`Assoc [ ("id", `String cid); ("xmpp", `Assoc [ ("domain", `String "c-1.cells.local") ]); ("ports", `Assoc [ ("xmpp_c2s", `Int 19000) ]); ("port_base", `Int 19000) ]);
  let old = Sys.getenv_opt "AGENTCTL_OCAML_ISOLATION" in
  Unix.putenv "AGENTCTL_OCAML_ISOLATION" "0";
  let p = Comms_service.render_config ~root ~cell_id:cid ~cell:(`Assoc [ ("id", `String cid); ("xmpp", `Assoc [ ("domain", `String "c-1.cells.local") ]); ("ports", `Assoc [ ("xmpp_c2s", `Int 19000) ]); ("port_base", `Int 19000) ]) in
  check (Sys.file_exists p) "config";
  (match old with Some v -> Unix.putenv "AGENTCTL_OCAML_ISOLATION" v | None -> Unix.putenv "AGENTCTL_OCAML_ISOLATION" "");
  print_endline "ok - comms config service")
