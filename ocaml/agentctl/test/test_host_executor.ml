let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let with_tmp f =
  let d = Filename.temp_file "agentctl-host-exec-" "" in
  Sys.remove d;
  Unix.mkdir d 0o700;
  let cleanup () = ignore (Sys.command (Printf.sprintf "rm -rf %s" (Filename.quote d))) in
  try let x = f d in cleanup (); x with e -> cleanup (); raise e

let test_spawn_and_stop () =
  with_tmp (fun dir ->
      let pidfile = Filename.concat dir "sleep.pid" in
      let log = Filename.concat dir "sleep.log" in
      let pid = Host_executor.spawn_detached ~argv:[ "/bin/sleep"; "10" ] ~log_path:log ~pidfile in
      check (pid > 0) "spawn pid";
      check (Host_executor.pid_alive pid) "alive";
      check (Host_executor.read_pid pidfile = Some pid) "pidfile";
      ignore (Host_executor.stop_pid ~pid ~secs:2.0 ());
      check (not (Host_executor.pid_alive pid)) "stopped")

let () = List.iter (fun (name, f) -> try f (); print_endline ("ok - " ^ name) with e -> Printf.eprintf "FAIL - %s: %s\n" name (Printexc.to_string e); exit 1) [ ("spawn/stop", test_spawn_and_stop) ]
