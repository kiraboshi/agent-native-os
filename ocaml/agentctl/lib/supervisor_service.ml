(** P2 supervisor control-channel operations. *)

let cgroup_dir ~cell =
  let rel = match Json_util.member "cgroup" cell with Some c -> Json_util.string_opt "path" c | None -> None in
  match rel with
  | None -> None
  | Some rel ->
      let name = Filename.basename rel in
      let cands = [ Filename.concat "/sys/fs/cgroup/agentctl-cells" name; Filename.concat "/sys/fs/cgroup" rel ] in
      List.find_opt (fun p -> Sys.file_exists p && Sys.is_directory p) cands

let pid_tree root_pid =
  let seen = Hashtbl.create 16 in
  let out = ref [] in
  let rec walk pid =
    if pid > 0 && not (Hashtbl.mem seen pid) then (
      Hashtbl.add seen pid ();
      out := pid :: !out;
      (try
         let task_dir = Printf.sprintf "/proc/%d/task" pid in
         Array.iter (fun tid ->
           match State_store.read_file (Printf.sprintf "/proc/%d/task/%s/children" pid tid) with
           | Some s -> String.split_on_char ' ' (String.trim s) |> List.iter (fun x -> match int_of_string_opt x with Some c -> walk c | None -> ())
           | None -> ()) (Sys.readdir task_dir)
       with _ -> ()))
  in
  walk root_pid;
  !out

let place_in_cgroup ~cell ~pid =
  match cgroup_dir ~cell with
  | None -> false
  | Some cg ->
      (try
         let oc = open_out_gen [ Open_creat; Open_wronly; Open_append ] 0o600 (Filename.concat cg "cgroup.procs") in
         output_string oc (string_of_int pid ^ "\n"); close_out oc; true
       with _ -> false)

let place_tree_in_cgroup ~cell ~pid = List.iter (fun p -> ignore (place_in_cgroup ~cell ~pid:p)) (pid_tree pid)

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
      if ok && action = "add" then (
        match State_store.read_cell root cell_id with
        | Ok cell -> (match State_store.read_file (Filename.concat run "supervisor.pid") with Some s -> (match int_of_string_opt (String.trim s) with Some p -> place_tree_in_cgroup ~cell ~pid:p | None -> ()) | None -> ())
        | Error _ -> ());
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
  let cell = match State_store.read_cell root cell_id with Ok c -> c | Error _ -> `Assoc [] in
  let tier = Json_util.string_default "tier" cell "same-uid" in
  let ctl_dir = Filename.concat run "control" in
  let dirs = [ run; ctl_dir; Filename.concat ctl_dir "add"; Filename.concat ctl_dir "stop"; Filename.concat ctl_dir "done"; Filename.concat run "probes" ] in
  List.iter (fun d -> State_store.rec_mkdir d) dirs;
  if tier = "service-account" then (
    let uid = Json_util.int_default "uid" cell 0 in
    let gid = Json_util.int_default "gid" cell 0 in
    List.iter (fun d ->
      (try Unix.chmod d 0o770 with _ -> ());
      (try Unix.chown d uid gid with _ -> ())) dirs);
  let cgroup = cgroup_dir ~cell in
  let base = Supervisor_contract.supervisor_argv ~python ~supervisor_bin ~run_dir:cdir ~log:(Filename.concat run "supervisor.log") ~cgroup services in
  let bpf_path = Filename.concat run "seccomp.bpf" in
  let seccomp_fd =
    if Cell_isolation_service.active ~cell then Seccomp_bpf.open_fd bpf_path else None
  in
  let seccomp_path = if seccomp_fd <> None then Some bpf_path else None in
  let argv = Cell_isolation_service.wrap ?seccomp_fd:(Option.map Obj.magic seccomp_fd) ?seccomp_path ~cell_id ~cell base in
  let pid =
    match env with
    | Some e -> Host_executor.spawn_detached_env ~argv ~env:e ~log_path:(Filename.concat run "supervisor.out.log") ~pidfile:(Supervisor_contract.supervisor_pid_path ~run_dir:run)
    | None -> Host_executor.spawn_detached ~argv ~log_path:(Filename.concat run "supervisor.out.log") ~pidfile:(Supervisor_contract.supervisor_pid_path ~run_dir:run)
  in
  (match seccomp_fd with Some fd -> (try Unix.close fd with _ -> ()) | None -> ());
  (match cgroup with
  | Some _ ->
      (* Python parity: bwrap spawns the supervisor a moment after fork; rescan
         the pid tree for up to 6s so the whole tree lands in the cgroup. *)
      let deadline = Unix.gettimeofday () +. 6.0 in
      while Unix.gettimeofday () < deadline do
        List.iter (fun p -> ignore (place_in_cgroup ~cell ~pid:p)) (pid_tree pid);
        Unix.sleepf 0.15
      done
  | None -> ());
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
