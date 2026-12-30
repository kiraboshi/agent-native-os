let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-comms-register-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  let spec = Spec.parse Spec.default_toml in
  match Cell_create.create ~root ~euid:1000 ~egid:1000 spec with
  | Error _ -> failwith "create"
  | Ok cell ->
      let cid = Json_util.string_default "id" cell "" in
      let cdir = State_store.cell_dir root cid in
      let cfg = Filename.concat (Filename.concat (Filename.concat cdir "comms") "prosody") "prosody.cfg.lua" in
      State_store.rec_mkdir (Filename.dirname cfg); let oc=open_out cfg in output_string oc "-- cfg\n"; close_out oc;
      let old=Sys.getenv_opt "PATH" in
      let bin=Filename.concat root "bin" in
      State_store.rec_mkdir bin; let p=Filename.concat bin "prosodyctl" in let oc=open_out p in output_string oc "#!/bin/sh\nexit 0\n"; close_out oc; Unix.chmod p 0o755;
      Unix.putenv "PATH" (bin ^ ":" ^ Option.value ~default:"/usr/bin:/bin" old);
      let r = Comms_register_service.register ~root ~cell_id:cid ~cell ~name:"alice" in
      check (Json_util.bool_default "ok" r false) "register";
      (match old with Some p -> Unix.putenv "PATH" p | None -> ());
      print_endline "ok - comms register service")
