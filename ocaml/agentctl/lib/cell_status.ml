(** State-derived cell status, including PID-file and mirror-health probes. *)

let pid_file_alive path =
  match State_store.read_file path with
  | None -> None
  | Some text -> (match int_of_string_opt (String.trim text) with Some pid when Exec.pid_alive pid -> Some pid | _ -> None)

let first_pidfile ~cell_dir ~name =
  let cands =
    [
      Filename.concat (Filename.concat cell_dir "run") (name ^ ".pid");
      Filename.concat (Filename.concat (Filename.concat cell_dir "comms") "prosody") "prosody.pid";
    ]
  in
  let rec loop = function
    | [] -> None
    | path :: rest ->
        if Sys.file_exists path then pid_file_alive path
        else loop rest
  in
  loop cands

let live_from_pidfiles ~cell_dir =
  let dsh = first_pidfile ~cell_dir ~name:"dsh" in
  let prosody = first_pidfile ~cell_dir ~name:"prosody" in
  `Assoc [ ("dsh_pid", match dsh with Some p -> `Int p | None -> `Null); ("prosody_pid", match prosody with Some p -> `Int p | None -> `Null); ("msgboard_pid", `Null) ]

let mirror_lag ~cell_dir =
  let spool = Filename.concat (Filename.concat cell_dir "mirror") "spool" in
  let seqs =
    if Sys.file_exists spool && Sys.is_directory spool then
      Sys.readdir spool |> Array.to_list
      |> List.filter_map (fun n ->
             if Filename.check_suffix n ".json" then
               let stem = Filename.chop_suffix n ".json" in
               if stem <> "" && String.for_all (fun c -> c >= '0' && c <= '9') stem then
                 int_of_string_opt stem
               else None
             else None)
      |> List.sort compare
    else []
  in
  match seqs with [] -> 0 | xs -> max 0 (List.hd (List.rev xs) - List.length xs)

let rec dir_bytes path =
  if not (Sys.file_exists path) then 0
  else if Sys.is_directory path then
    Sys.readdir path |> Array.to_list
    |> List.fold_left (fun acc name -> acc + dir_bytes (Filename.concat path name)) 0
  else (try (Unix.stat path).Unix.st_size with Unix.Unix_error _ -> 0)

let count_dat_files path =
  if not (Sys.file_exists path && Sys.is_directory path) then 0
  else
    Sys.readdir path |> Array.to_list
    |> List.filter (fun name -> Filename.check_suffix name ".dat")
    |> List.length

let cgroup_dir ~cgroup_root ~rel =
  let rel = String.trim rel in
  if rel = "" then None
  else
    let name = Filename.basename rel in
    let cands =
      [
        Filename.concat (Filename.concat cgroup_root "agentctl-cells") name;
        Filename.concat cgroup_root rel;
      ]
    in
    List.find_opt (fun p -> Sys.file_exists p && Sys.is_directory p) cands

let shared_vhost_budget ~runtime ~(cell : Yojson.Safe.t) =
  match Json_util.member "xmpp" cell with
  | Some (`Assoc xmpp) when Json_util.string_default "mode" (`Assoc xmpp) "" = "shared-vhost" ->
      let domain = Json_util.string_default "domain" (`Assoc xmpp) "" in
      let shared = Filename.concat runtime "xmpp-shared" in
      let data_dir = Msgboard_argv_contract.shared_vhost_data_dir ~shared_xmpp_dir:shared ~domain in
      let accounts = count_dat_files (Filename.concat data_dir "accounts") in
      let bytes = dir_bytes data_dir in
      let accounts_max = Shared_vhost_accounting_contract.accounts_max ~xmpp:(`Assoc xmpp) in
      let bytes_max = Shared_vhost_accounting_contract.bytes_max ~xmpp:(`Assoc xmpp) in
      Some (Shared_vhost_accounting_contract.budget ~accounts ~bytes ~accounts_max ~bytes_max)
  | _ -> None

let health ~cell_dir ~cgroup_path ~runtime ~(cell : Yojson.Safe.t) =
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
  { Cell_state.memory_pressure_avg10 = pressure; oom_kill; mirror_lag = lag; cgroup_available = cg_available; shared_budget = shared_vhost_budget ~runtime ~cell }

let status_view ?(cgroup_root = "/sys/fs/cgroup") ~root ~cell_id () =
  match State_store.read_cell root cell_id with
  | Error e -> Error e
  | Ok cell ->
      let cdir = State_store.cell_dir root cell_id in
      let live = live_from_pidfiles ~cell_dir:cdir in
      let cgroup = match Json_util.member "cgroup" cell with Some (`Assoc f) -> Json_util.string_opt "path" (`Assoc f) | _ -> None in
      let cg_path = match cgroup with Some rel -> cgroup_dir ~cgroup_root ~rel | None -> None in
      let runtime = Filename.concat root "runtime" in
      let view = Cell_state.status_view ~cell_id ~cell ~live ~health:(health ~cell_dir:cdir ~cgroup_path:cg_path ~runtime ~cell) in
      let memory_max =
        match Json_util.member "cgroup" cell with
        | Some (`Assoc f) -> Json_util.string_default "memory_max" (`Assoc f) "8G"
        | _ -> "8G"
      in
      let budget =
        Policy.session_budget_check ~memory_max ~requested_sessions:1
          ~session_memory_bytes:(Int64.of_int (4 * 1024 * 1024 * 1024))
      in
      let fields =
        match view with
        | `Assoc f -> `Assoc (("budget", budget) :: List.remove_assoc "budget" f)
        | _ -> view
      in
      Ok fields

let gc_candidates ~root ~now =
  let base = Filename.concat root "cells" in
  let cells =
    if Sys.file_exists base && Sys.is_directory base then
      Sys.readdir base |> Array.to_list |> List.sort String.compare |> List.filter_map (fun cid -> match State_store.read_cell root cid with Ok c -> Some (cid, c) | Error _ -> None)
    else []
  in
  Cell_commands.gc_view ~now ~cells ~dry_run:true
