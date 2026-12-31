let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-audit-cli-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  let r = Audit_cli_service.verify ~root ~session:None ~all:false ~central:true in
  check (match r with Ok j -> Json_util.bool_default "ok" j true = false | Error _ -> false) "missing";
  let r = Audit_cli_service.verify ~root ~session:None ~all:false ~central:false in
  check (match r with Error e -> e = "agentctl: no session exists; run `agentctl create` first" | Ok _ -> false) "no session error";
  print_endline "ok - audit cli service")
