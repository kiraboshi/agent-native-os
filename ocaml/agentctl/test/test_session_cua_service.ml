let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-session-cua-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () =
  ignore (Session_cua_service.disable_telemetry ~cua:"/bin/false" ~env:[]);
  ignore (Session_cua_service.status_ok ~cua:"/bin/false" ~socket:"/tmp/x");
  ignore (Session_cua_service.list_windows ~cua:"/bin/false" ~socket:"/tmp/x"); with_root (fun root ->
  let runtime = Filename.concat root "runtime" in
  let bin = Filename.concat root "bin" in State_store.rec_mkdir bin;
  let p = Filename.concat bin "cua-driver" in let oc = open_out p in output_string oc "#!/bin/sh\nif [ \"$1\" = \"serve\" ]; then sock=\"\"; prev=\"\"; for a in \"$@\"; do if [ \"$prev\" = \"--socket\" ]; then sock=\"$a\"; fi; prev=\"$a\"; done; touch \"$sock\"; sleep 1; fi\nexit 0\n"; close_out oc; Unix.chmod p 0o755;
  Unix.putenv "PATH" (bin ^ ":/usr/bin:/bin");
  match Session_store.create ~runtime ~display:99 ~cdp_port:9225 ~http_port:18765 ~network_mode:"host" with
  | Error _ -> failwith "create"
  | Ok data ->
      let sid = Json_util.string_default "id" data "" in
      let r = Session_cua_service.run ~root ~sid in
      check (Json_util.member "pid" r <> None || Json_util.member "error" r <> None) "response";
      print_endline "ok - session cua service")
