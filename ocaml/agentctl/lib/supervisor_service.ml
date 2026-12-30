(** P2 supervisor control-channel operations. *)

let supervisor_alive ~root cell_id =
  let pidfile = Filename.concat (Filename.concat (State_store.cell_dir root cell_id) "run") "supervisor.pid" in
  match State_store.read_file pidfile with
  | Some s -> (try Host_executor.pid_alive (int_of_string (String.trim s)) with _ -> false)
  | None -> false

let control ~root ~cell_id ~action ~name ~cmd ~env ~timeout =
  let run = Filename.concat (State_store.cell_dir root cell_id) "run" in
  let ctl = Filename.concat run "control" in
  List.iter (fun sub -> State_store.rec_mkdir (Filename.concat ctl sub)) [ "add"; "stop"; "done" ];
  let token = String.sub (Digest.to_hex (Digest.string (string_of_float (Unix.gettimeofday ())))) 0 8 in
  let fname = Printf.sprintf "%s-%s-%s.json" action name token in
  let req = Filename.concat (Filename.concat ctl action) fname in
  let payload = Supervisor_contract.control_request ~action ~name ~cmd ~env in
  let oc = open_out req in output_string oc (Yojson.Safe.to_string payload); close_out oc;
  let done_path = Filename.concat (Filename.concat ctl "done") fname in
  let deadline = Unix.gettimeofday () +. timeout in
  let rec wait () =
    if Sys.file_exists done_path then (
      let ok = match State_store.read_file done_path with Some s -> String.trim s = "ok" | None -> false in
      (try Unix.unlink done_path with _ -> ());
      ok)
    else if Unix.gettimeofday () >= deadline then false
    else (Unix.sleepf 0.05; wait ())
  in
  wait ()

let add ~root ~cell_id ~name ~cmd ~env =
  control ~root ~cell_id ~action:"add" ~name ~cmd ~env ~timeout:15.0

let stop ~root ~cell_id ~name =
  control ~root ~cell_id ~action:"stop" ~name ~cmd:[] ~env:None ~timeout:15.0


let spawn ~env ~root ~cell_id ~services =
  let cdir = State_store.cell_dir root cell_id in
  let run = Filename.concat cdir "run" in
  State_store.rec_mkdir run;
  let checkout = Option.value ~default:(Sys.getcwd ()) (Sys.getenv_opt "AGENTCTL_CHECKOUT") in
  let supervisor_bin = Filename.concat checkout "src/cell_supervisor.py" in
  let python = if Sys.file_exists "/usr/bin/python3" then "/usr/bin/python3" else Option.value ~default:"python3" (Sys.getenv_opt "AGENTCTL_PYTHON") in
  let base = Supervisor_contract.supervisor_argv ~python ~supervisor_bin ~run_dir:cdir ~log:(Filename.concat run "supervisor.log") ~cgroup:None services in
  let cell = match State_store.read_cell root cell_id with Ok c -> c | Error _ -> `Assoc [] in
  let argv = Cell_isolation_service.wrap ~cell_id ~cell base in
  let pid =
    match env with
    | Some e -> Host_executor.spawn_detached_env ~argv ~env:e ~log_path:(Filename.concat run "supervisor.out.log") ~pidfile:(Supervisor_contract.supervisor_pid_path ~run_dir:run)
    | None -> Host_executor.spawn_detached ~argv ~log_path:(Filename.concat run "supervisor.out.log") ~pidfile:(Supervisor_contract.supervisor_pid_path ~run_dir:run)
  in
  pid

let stop_supervisor ~root ~cell_id =
  let cdir = State_store.cell_dir root cell_id in
  let pidfile = Filename.concat (Filename.concat cdir "run") "supervisor.pid" in
  let stopped = ref [] in
  (match State_store.read_file pidfile with
  | Some s -> (match int_of_string_opt (String.trim s) with Some pid when Host_executor.pid_alive pid -> ignore (Host_executor.stop_pid ~pid ~secs:8.0 ()); stopped := pid :: !stopped | _ -> ())
  | None -> ());
  (try Unix.unlink pidfile with _ -> ());
  let inner = Filename.concat (Filename.concat cdir "run") "supervisor.inner.pid" in
  (match State_store.read_file inner with Some s -> (match int_of_string_opt (String.trim s) with Some pid when Host_executor.pid_alive pid -> ignore (Host_executor.stop_pid ~pid ~secs:3.0 ()); stopped := pid :: !stopped | _ -> ()) | None -> ());
  (try Unix.unlink inner with _ -> ());
  let run = Filename.concat cdir "run" in
  List.iter (fun name -> let pf = Filename.concat run (name ^ ".pid") in
    (match State_store.read_file pf with Some s -> (match int_of_string_opt (String.trim s) with Some pid when Host_executor.pid_alive pid -> ignore (Host_executor.stop_pid ~pid ~secs:5.0 ()); stopped := pid :: !stopped | _ -> ()) | None -> ());
    (try Unix.unlink pf with _ -> ())) [ "prosody"; "msgboard"; "dsh"; "quota" ];
  !stopped
