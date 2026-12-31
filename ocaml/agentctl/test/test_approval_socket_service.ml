let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-approval-sock-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  let sock = Approval_server_service.socket_path root in
  let pid = Unix.fork () in
  if pid = 0 then (Approval_socket_service.serve ~root ~timeout:2.0; exit 0);
  let rec wait n = if Sys.file_exists sock || n <= 0 then () else (Unix.sleepf 0.05; wait (n-1)) in
  wait 40;
  check (Sys.file_exists sock) "socket";
  let fd = Unix.socket Unix.PF_UNIX Unix.SOCK_STREAM 0 in
  Unix.connect fd (Unix.ADDR_UNIX sock);
  let msg = "{\"op\":\"list\"}\n" in
  ignore (Unix.write_substring fd msg 0 (String.length msg));
  let line = Approval_socket_service.read_line fd in
  Unix.close fd;
  check (String.length line > 0) "response";
  (try Unix.kill pid Sys.sigkill with _ -> ());
  ignore (Unix.waitpid [] pid);
  print_endline "ok - approval socket service")
