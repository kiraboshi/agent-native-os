let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-task-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  let r = Session_task_service.run ~root ~sid:"missing" in
  check (match r with Error _ -> true | Ok _ -> false) "error";
  print_endline "ok - session task service")
