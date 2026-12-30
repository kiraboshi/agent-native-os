let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-bridge-listener-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  let sock = Filename.concat root "bridge.sock" in
  let pid = Unix.fork () in
  if pid = 0 then (ignore (Cell_bridge_listener_service.run ~root ~socket:(Some sock) ~timeout:0.2 ~once:true ~gap_timeout:5.0 ~cell:"c-1" ()); exit 0);
  let rec wait n = if Sys.file_exists sock || n <= 0 then () else (Unix.sleepf 0.02; wait (n-1)) in
  wait 50;
  let s = Unix.socket Unix.PF_UNIX Unix.SOCK_DGRAM 0 in
  ignore (Unix.sendto s (Bytes.of_string "hello") 0 5 [] (Unix.ADDR_UNIX sock));
  Unix.close s;
  ignore (Unix.waitpid [] pid);
  let h = Cell_bridge_service.status ~root in
  check (Json_util.bool_default "ok" h false) "status";
  print_endline "ok - cell bridge listener service")
