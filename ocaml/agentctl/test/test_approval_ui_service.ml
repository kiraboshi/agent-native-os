let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-approval-ui-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  let r = Approval_ui_service.tick ~root ~now:100.0 in
  check (Json_util.bool_default "ok" r false) "tick";
  print_endline "ok - approval ui service")
