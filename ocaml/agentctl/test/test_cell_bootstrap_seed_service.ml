let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-bootstrap-seed-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let write_tool dir name script =
  let p=Filename.concat dir name in let oc=open_out p in output_string oc "#!/bin/sh\n"; output_string oc script; close_out oc; Unix.chmod p 0o755
let () = with_root (fun root ->
  let spec = Spec.parse Spec.default_toml in
  match Cell_create.create ~root ~euid:1000 ~egid:1000 spec with
  | Error _ -> failwith "create"
  | Ok cell ->
      let cid = Json_util.string_default "id" cell "" in
      let c = match State_store.read_cell root cid with Ok c -> c | Error _ -> failwith "read" in
      let ports = match Json_util.member "ports" c with Some (`Assoc f) -> f | _ -> [] in
      let ports = List.map (fun (k,v) -> if k = "msgboard" then (k, `Int 1) else (k,v)) ports in
      let c = match c with `Assoc f -> `Assoc (("ports", `Assoc ports) :: List.remove_assoc "ports" f) | _ -> c in
      State_store.write_cell root cid c;
      let bin=Filename.concat root "bin" in State_store.rec_mkdir bin;
      write_tool bin "agent-xmpp" "exit 0\n";
      let old=Sys.getenv_opt "PATH" in
      let old_timeout=Sys.getenv_opt "AGENTCTL_BOOTSTRAP_ONLINE_TIMEOUT" in
      Unix.putenv "AGENTCTL_BOOTSTRAP_ONLINE_TIMEOUT" "0.1";
      Unix.putenv "PATH" (bin ^ ":/usr/bin:/bin");
      let r = Cell_bootstrap_service.run ~root ~cell_id:cid ~only:(Some "seed") ~skip_online_wait:true () in
      check (Json_util.member "ok" r <> None) "response";
      (match old with Some p -> Unix.putenv "PATH" p | None -> ());
      (match old_timeout with Some p -> Unix.putenv "AGENTCTL_BOOTSTRAP_ONLINE_TIMEOUT" p | None -> ());
      print_endline "ok - cell bootstrap seed service")
