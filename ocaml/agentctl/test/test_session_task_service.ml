let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-task-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  let r = Session_task_service.run ~root ~sid:"missing" in
  check (match r with Error _ -> true | Ok _ -> false) "error";
  let w = Session_task_service.watch ~root ~sid:"missing" ~interval:0.0 ~max_ticks:0 in
  check (Json_util.bool_default "ok" w false) "watch";
  print_endline "ok - session task service")
