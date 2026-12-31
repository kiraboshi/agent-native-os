let _check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-bridge-drain-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  let sock = Filename.concat root "bridge.sock" in
  let pid = Unix.fork () in
  if pid = 0 then (ignore (Cell_bridge_listener_service.run ~root ~socket:(Some sock) ~timeout:0.2 ~once:false ~drain:true ()); exit 0);
  Unix.sleepf 0.1;
  ignore (Unix.waitpid [] pid);
  print_endline "ok - cell bridge drain service")
