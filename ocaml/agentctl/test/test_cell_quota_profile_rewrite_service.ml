let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-qrewrite-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  let pdir=Filename.concat root "dsh-home/profiles/cell" in State_store.rec_mkdir pdir;
  let patch=Filename.concat pdir "cordis.patch.yml" in
  let oc=open_out patch in output_string oc "baseURL: old\napiKeyEnv: OLD\n"; close_out oc;
  let cell=`Assoc [ ("dsh", `Assoc [ ("profile", `String "cell") ]); ("quota", `Assoc [ ("port", `Int 1234); ("provider", `String "trymorse") ]) ] in
  Cell_quota_service.rewrite_profile ~root ~cell_id:"c-1" ~cell;
  check (Sys.file_exists (Quota_proxy_contract.profile_patch_path ~cell_dir:root ~profile:"cell")) "patch";
  print_endline "ok - cell quota profile rewrite service")
