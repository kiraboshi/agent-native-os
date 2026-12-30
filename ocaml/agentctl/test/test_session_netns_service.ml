let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-netns-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  let runtime = Filename.concat root "runtime" in
  let data = `Assoc [("network_mode",`String "host")] in
  check (Session_netns_service.start ~runtime ~sid:"s" data = None) "host";
  print_endline "ok - session netns service")
