let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-approval-server-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  let r = Approval_server_service.handle ~root ~now:100.0 ~op:"request" (`Assoc [("action",`String "x");("detail",`String "y");("ttl",`Int 10)]) in
  check (Json_util.bool_default "ok" r false) "request";
  let l = Approval_server_service.handle ~root ~now:100.0 ~op:"list" (`Assoc []) in
  check (Json_util.bool_default "ok" l false) "list";
  print_endline "ok - approval server service")
