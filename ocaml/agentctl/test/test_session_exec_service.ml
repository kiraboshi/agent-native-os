let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-exec-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  let runtime = Filename.concat root "runtime" in
  match Session_store.create ~runtime ~display:99 ~cdp_port:9225 ~http_port:18765 ~network_mode:"host" with
  | Error _ -> failwith "create"
  | Ok data ->
      let sid = Json_util.string_default "id" data "" in
      let data = match data with `Assoc f -> `Assoc (("status", `String "running") :: List.remove_assoc "status" f) | _ -> data in
      State_store.write_session runtime sid data;
      let r = Session_exec_service.run ~root ~sid ~cmd:[ "--"; "/bin/echo"; "hi" ] ~timeout:5.0 in
      check (match r with Ok j -> Json_util.string_default "stdout" j "" = "hi\n" | Error _ -> false) "exec";
      print_endline "ok - session exec service")
