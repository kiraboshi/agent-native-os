(** P2 supervisor command and control-channel contracts. *)

let supervisor_argv ~python ~supervisor_bin ~run_dir ~log ~cgroup services =
  let base = [ python; supervisor_bin; "--run"; run_dir; "--log"; log ] in
  let base = match cgroup with Some cg -> base @ [ "--cgroup"; cg ] | None -> base in
  List.fold_left (fun acc (name, cmd) -> acc @ [ "--service"; name; "--" ] @ cmd) base services

let control_add_path ~run_dir ~name = Filename.concat (Filename.concat (Filename.concat run_dir "control") "add") name
let control_stop_path ~run_dir ~name = Filename.concat (Filename.concat (Filename.concat run_dir "control") "stop") name
let control_done_path ~run_dir ~name = Filename.concat (Filename.concat (Filename.concat run_dir "control") "done") name

let pid_path ~run_dir ~name = Filename.concat run_dir (name ^ ".pid")
let supervisor_pid_path ~run_dir = pid_path ~run_dir ~name:"supervisor"
let inner_pid_path ~run_dir = pid_path ~run_dir ~name:"supervisor.inner"

let control_request ~action ~name ~cmd ~env =
  match action with
  | "add" ->
      `Assoc
        ([ ("name", `String name); ("cmd", `List (List.map (fun s -> `String s) cmd)) ]
        @ match env with None -> [] | Some e -> [ ("env", `Assoc (List.map (fun (k, v) -> (k, `String v)) e)) ])
  | _ -> `String name
