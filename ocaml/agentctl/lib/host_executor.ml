(** P2 host executor: real detached process spawning for cell lifecycle. *)

let read_pid path =
  match State_store.read_file path with
  | None -> None
  | Some s -> int_of_string_opt (String.trim s)

let write_pid path pid =
  State_store.rec_mkdir (Filename.dirname path);
  let oc = open_out_gen [ Open_creat; Open_trunc; Open_wronly; Open_binary ] 0o600 path in
  output_string oc (string_of_int pid ^ "\n");
  close_out oc

let pid_alive pid =
  if not (Exec.pid_alive pid) then false
  else
    match State_store.read_file (Printf.sprintf "/proc/%d/stat" pid) with
    | Some s -> (
        match String.rindex_opt s ')' with
        | Some i when i + 2 < String.length s ->
            let state = s.[i + 2] in
            state <> 'Z'
        | _ -> true)
    | None -> false

let wait_port ~port ?(secs = 10.0) () =
  let deadline = Unix.gettimeofday () +. secs in
  let rec loop () =
    if Exec.port_open ~host:"127.0.0.1" ~port then true
    else if Unix.gettimeofday () >= deadline then false
    else (Unix.sleepf 0.25; loop ())
  in
  loop ()

let spawn_logged ~argv ~log_path ~pidfile =
  State_store.rec_mkdir (Filename.dirname log_path);
  State_store.rec_mkdir (Filename.dirname pidfile);
  let fd =
    Unix.openfile log_path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_APPEND ] 0o600
  in
  let pid =
    match argv with
    | [] -> failwith "host_executor: empty argv"
    | prog :: _ ->
        Unix.create_process prog (Array.of_list argv) Unix.stdin fd fd
  in
  (try Unix.close fd with Unix.Unix_error _ -> ());
  write_pid pidfile pid;
  pid

let spawn_detached_env ~argv ~env:(env : (string * string) list) ~log_path ~pidfile =
  State_store.rec_mkdir (Filename.dirname log_path);
  State_store.rec_mkdir (Filename.dirname pidfile);
  match Unix.fork () with
  | 0 ->
      ignore (Unix.setsid ());
      let devnull = Unix.openfile "/dev/null" [ Unix.O_RDWR ] 0 in
      Unix.dup2 devnull Unix.stdin;
      let fd =
        try Unix.openfile log_path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_APPEND ] 0o600
        with Unix.Unix_error _ -> devnull
      in
      Unix.dup2 fd Unix.stdout;
      Unix.dup2 fd Unix.stderr;
      (match argv with
      | [] -> ()
      | prog :: _ -> Unix.execvpe prog (Array.of_list argv) (Array.of_list (List.map (fun (k, v) -> k ^ "=" ^ v) env)));
      exit 127
  | pid ->
      State_store.rec_mkdir (Filename.dirname log_path);
      State_store.rec_mkdir (Filename.dirname pidfile);
      write_pid pidfile pid;
      pid

let spawn_detached ~argv ~log_path ~pidfile =
  State_store.rec_mkdir (Filename.dirname log_path);
  State_store.rec_mkdir (Filename.dirname pidfile);
  match Unix.fork () with
  | 0 ->
      ignore (Unix.setsid ());
      let devnull = Unix.openfile "/dev/null" [ Unix.O_RDWR ] 0 in
      Unix.dup2 devnull Unix.stdin;
      let fd =
        try Unix.openfile log_path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_APPEND ] 0o600
        with Unix.Unix_error _ -> devnull
      in
      Unix.dup2 fd Unix.stdout;
      Unix.dup2 fd Unix.stderr;
      (match argv with
      | [] -> ()
      | prog :: _ -> Unix.execvp prog (Array.of_list argv));
      exit 127
  | pid ->
      State_store.rec_mkdir (Filename.dirname log_path);
      State_store.rec_mkdir (Filename.dirname pidfile);
      write_pid pidfile pid;
      pid

let stop_pid ~pid ?(secs = 5.0) () =
  try
    Unix.kill pid Sys.sigterm;
    let deadline = Unix.gettimeofday () +. secs in
    let rec wait () =
      if not (pid_alive pid) then true
      else if Unix.gettimeofday () >= deadline then false
      else (Unix.sleepf 0.1; wait ())
    in
    if wait () then true
    else (
      (try Unix.kill pid Sys.sigkill with Unix.Unix_error _ -> ());
      true)
  with Unix.Unix_error _ -> true

let stop_pidfile path =
  match read_pid path with
  | Some pid -> ignore (stop_pid ~pid ()); true
  | None -> false
