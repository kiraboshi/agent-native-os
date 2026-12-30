let _check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-qprofile-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  let profile = "default" in
  let pdir = Filename.concat root "dsh-home/profiles/default" in
  State_store.rec_mkdir pdir;
  let patch = Filename.concat pdir "cordis.patch.yml" in
  let oc = open_out patch in output_string oc "baseURL: old\napiKeyEnv: OLD\n"; close_out oc;
  let r = Cell_quota_profile_service.rewrite ~cell_dir:root ~profile ~base_url:"http://127.0.0.1:1234/v1" ~proxy_key:None in
  if Result.is_error r then failwith "rewrite";
  print_endline "ok - cell quota profile service")
