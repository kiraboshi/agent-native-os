let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-session-start-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  let runtime = Filename.concat root "runtime" in
  match Session_store.create ~runtime ~display:99 ~cdp_port:9225 ~http_port:18765 ~network_mode:"host" with
  | Error _ -> failwith "create"
  | Ok data ->
      let sid = Json_util.string_default "id" data "" in
      let bin = Filename.concat root "bin" in
      State_store.rec_mkdir bin;
      List.iter (fun n -> let p = Filename.concat bin n in let oc = open_out p in output_string oc "#!/bin/sh\nexit 0\n"; close_out oc; Unix.chmod p 0o755) [ "xauth"; "Xvfb"; "dbus-daemon"; "python3"; "xfwm4"; "chromium" ];
      Unix.putenv "PATH" (bin ^ ":/usr/bin:/bin");
      let r = Session_start_service.run ~root ~sid in
      check (Json_util.bool_default "ok" r false || Json_util.member "error" r <> None) "response";
      print_endline "ok - session start service")
