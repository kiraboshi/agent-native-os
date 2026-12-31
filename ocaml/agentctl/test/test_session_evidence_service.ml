let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-session-evidence-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  let runtime = Filename.concat root "runtime" in
  match Session_store.create ~runtime ~display:99 ~cdp_port:9225 ~http_port:18765 ~network_mode:"host" with
  | Error _ -> failwith "create"
  | Ok data ->
      let sid = Json_util.string_default "id" data "" in
      let out = Filename.concat root "out" in
      let r = Session_evidence_service.run ~root ~sid ~out_opt:(Some out) in
      check (Json_util.bool_default "ok" r false) "ok";
      check (Sys.file_exists (Filename.concat out "state.json")) "state";
      print_endline "ok - session evidence service")
