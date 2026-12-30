let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-ownership-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  let runtime = Filename.concat root "runtime" in
  match Session_store.create ~runtime ~display:99 ~cdp_port:9225 ~http_port:18765 ~network_mode:"host" with
  | Error _ -> failwith "create"
  | Ok data ->
      let sid = Json_util.string_default "id" data "" in
      let r = Session_ownership_service.setup ~runtime ~sid in
      check (match r with Ok j -> Json_util.bool_default "ok" j false | Error _ -> false) "setup";
      print_endline "ok - session ownership service")
