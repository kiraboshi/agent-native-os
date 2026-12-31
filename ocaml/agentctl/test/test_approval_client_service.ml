let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-approval-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  let r = Approval_client_service.request ~root ~action:"" ~detail:"" ~ttl:0 ~agent:"" ~session:None in
  check (Json_util.bool_default "ok" r true = false) "invalid";
  print_endline "ok - approval client service")
