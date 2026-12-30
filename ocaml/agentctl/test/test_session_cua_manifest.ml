let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-cua-manifest-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  let bp, dp = Session_cua_manifest.write_for_session ~session_dir:root ~origin:"http://127.0.0.1:18765" ~pid:123 ~window_id:456 in
  check (Sys.file_exists bp) "browser";
  check (Sys.file_exists dp) "desktop";
  let b = match State_store.read_json bp with Ok j -> j | Error _ -> failwith "read" in
  check (Json_util.int_default "version" b 0 = 3) "version";
  check (Json_util.member "resources" b <> None) "resources";
  print_endline "ok - session cua manifest")
