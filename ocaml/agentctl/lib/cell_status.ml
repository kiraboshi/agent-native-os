(** State-derived cell status, including PID-file and mirror-health probes. *)

let pid_file_alive path =
  match State_store.read_file path with
  | None -> None
  | Some text -> (match int_of_string_opt (String.trim text) with Some pid when Exec.pid_alive pid -> Some pid | _ -> None)

let live_from_pidfiles ~cell_dir =
  let dsh = pid_file_alive (Filename.concat (Filename.concat cell_dir "run") "dsh.pid") in
  let prosody =
    match pid_file_alive (Filename.concat (Filename.concat cell_dir "run") "prosody.pid") with
    | Some p -> Some p
    | None -> pid_file_alive (Filename.concat (Filename.concat (Filename.concat cell_dir "comms") "prosody") "prosody.pid")
  in
  `Assoc [ ("dsh_pid", match dsh with Some p -> `Int p | None -> `Null); ("prosody_pid", match prosody with Some p -> `Int p | None -> `Null); ("msgboard_pid", `Null) ]

let mirror_lag ~cell_dir =
  let spool = Filename.concat (Filename.concat cell_dir "mirror") "spool" in
  let seqs =
    if Sys.file_exists spool && Sys.is_directory spool then
      Sys.readdir spool |> Array.to_list |> List.filter_map (fun n -> if Filename.check_suffix n ".json" then int_of_string_opt (Filename.chop_suffix n ".json") else None) |> List.sort compare
    else []
  in
  match seqs with [] -> 0 | xs -> max 0 (List.hd (List.rev xs) - List.length xs)

let health ~cell_dir ~cgroup_path =
  let lag = mirror_lag ~cell_dir in
  let cg_available = match cgroup_path with Some p -> Sys.file_exists p && Sys.is_directory p | None -> false in
  let pressure, oom_kill =
    match cgroup_path with
    | Some p when cg_available ->
        let read name = match State_store.read_file (Filename.concat p name) with Some t -> t | None -> "" in
        (Cell_health_parse.parse_memory_pressure (read "memory.pressure"),
         Cell_health_parse.parse_oom_kill (read "memory.events"))
    | _ -> (0.0, 0)
  in
  { Cell_state.memory_pressure_avg10 = pressure; oom_kill; mirror_lag = lag; cgroup_available = cg_available; shared_budget = None }

let status_view ~root ~cell_id =
  match State_store.read_cell root cell_id with
  | Error e -> Error e
  | Ok cell ->
      let cdir = State_store.cell_dir root cell_id in
      let live = live_from_pidfiles ~cell_dir:cdir in
      let cgroup = match Json_util.member "cgroup" cell with Some (`Assoc f) -> List.assoc_opt "path" f | _ -> None in
      let cg_path = match cgroup with Some (`String p) -> Some p | _ -> None in
      Ok (Cell_state.status_view ~cell_id ~cell ~live ~health:(health ~cell_dir:cdir ~cgroup_path:cg_path))

let gc_candidates ~root ~now =
  let base = Filename.concat root "cells" in
  let cells =
    if Sys.file_exists base && Sys.is_directory base then
      Sys.readdir base |> Array.to_list |> List.sort String.compare |> List.filter_map (fun cid -> match State_store.read_cell root cid with Ok c -> Some (cid, c) | Error _ -> None)
    else []
  in
  Cell_commands.gc_view ~now ~cells ~dry_run:true
