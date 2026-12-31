(** State-derived session status and stop behavior. *)

let pid_alive pid = Exec.pid_alive pid

let live_pids data =
  match Json_util.member "pids" data with
  | Some (`Assoc f) ->
      List.map (fun (k, v) -> match v with `Int pid -> (k, pid, pid_alive pid) | _ -> (k, 0, false)) f
  | _ -> []

let status_view ~runtime ~sid =
  match State_store.read_session runtime sid with
  | Error e -> Error e
  | Ok (_, data) ->
      let display_int = Json_util.int_default "display" data 0 in
      let display = Printf.sprintf ":%d" display_int in
      let cdp = Json_util.int_default "cdp_port" data 0 in
      let http = Json_util.int_default "http_port" data 0 in
      let sdir = State_store.session_dir runtime sid in
      let home = Session_paths.home sdir in
      let live = live_pids data in
      let pids =
        `Assoc
          (List.map
             (fun (k, pid, alive) ->
               let base = [ ("pid", `Int pid); ("alive", `Bool alive) ] in
               let base =
                 if alive then
                   try base @ [ ("uid", `Int (Unix.stat (Printf.sprintf "/proc/%d" pid)).Unix.st_uid) ] with _ -> base
                 else base
               in
               (k, `Assoc base))
             live)
      in
      ignore pids;
      let xvfb_socket = Sys.file_exists (Printf.sprintf "/tmp/.X11-unix/X%d" display_int) in
      let cdp_open = Exec.port_open ~host:"127.0.0.1" ~port:cdp in
      let http_open = Exec.port_open ~host:"127.0.0.1" ~port:http in
      let cua_socket = Session_paths.cua_socket sid in
      let cua_browser_socket = Session_paths.cua_browser_socket sid in
      let dbus_socket = Session_paths.dbus_socket sid in
      let network_mode = Json_util.string_default "network_mode" data "host" in
      let netns_pid = match Json_util.member "pids" data with Some (`Assoc f) -> (match List.assoc_opt "netns" f with Some (`Int p) -> Some p | _ -> None) | _ -> None in
      let network_isolated = Session_view.network_isolated ~network_mode ~netns_pid && (match netns_pid with Some pid -> Sys.file_exists (Printf.sprintf "/proc/%d/ns/net" pid) | None -> false) in
      let checks = ref [] in
      let add k v = checks := !checks @ [ (k, v) ] in
      (match Session_paths.cgroup_path data with
      | Some cg ->
          (try add "cgroup_members" (`Int (List.length (String.split_on_char ' ' (String.trim (Option.value ~default:"" (State_store.read_file (Filename.concat cg "cgroup.procs")))) |> List.filter (fun s -> s <> "")))) with _ -> ());
          (try match State_store.read_file (Filename.concat cg "pids.current") with Some s -> add "cgroup_pids_current" (`String (String.trim s)) | None -> () with _ -> ());
          (try match State_store.read_file (Filename.concat cg "memory.current") with Some s -> add "cgroup_memory_current" (`String (String.trim s)) | None -> () with _ -> ())
      | None -> ());
      add "xvfb_socket" (`Bool xvfb_socket);
      add "cdp_port" (`Bool cdp_open);
      add "http_port" (`Bool http_open);
      add "cua_socket" (`Bool (Sys.file_exists cua_socket));
      add "cua_browser_socket" (`Bool (Sys.file_exists cua_browser_socket));
      add "dbus_socket" (`Bool (Sys.file_exists dbus_socket));
      add "network_isolated" (`Bool network_isolated);
      add "atspi_bus" (`Bool false);
      add "foreground_input" (`Bool false);
      let base =
        Session_view.base_view ~id:sid
          ~status:(Json_util.string_default "status" data "")
          ~host_id:(match Json_util.string_opt "host_id" data with Some h when h <> "" -> Some h | _ -> (match Sys.getenv_opt "AGENTCTL_HOST" with Some h when h <> "" -> Some h | _ -> None))
          ~host_root:(Filename.dirname runtime)
          ~service_account:(Json_util.string_opt "service_account" data)
          ~display ~cdp_port:cdp ~http_port:http
          ~screen:(Json_util.string_default "screen" data "")
          ~cua_mode:(Json_util.string_default "cua_mode" data "standard")
          ~network_mode
          ~sandbox_policy:(Json_util.member "sandbox_policy" data)
          ~egress_policy:(Json_util.member "egress_policy" data)
          ~fail_closed:(Json_util.bool_default "fail_closed" data false)
          ~paths:(Session_view.paths ~dir:sdir ~home ~xauthority:(Session_paths.xauthority sdir) ~chrome_profile:(Session_paths.chrome_profile sdir) ~cua_socket ~cua_browser_socket ~audit:(State_store.session_audit_path runtime sid) ~manifest:(Session_paths.manifest_path sdir) ~desktop_manifest:(Session_paths.desktop_manifest_path sdir))
          ~pids:(List.map (fun (k, p, _) -> (k, p)) live)
      in
      let fields = match base with `Assoc f -> f | _ -> [] in
      let fields = List.remove_assoc "checks" fields @ [ ("checks", `Assoc !checks) ] in
      let fields = fields @ (match Json_util.member "toolchain" data with Some tc -> [ ("toolchain", tc) ] | None -> [ ("toolchain", `Null) ]) in
      let fields = fields @ [ ("cgroup", match Json_util.member "cgroup" data with Some v -> v | None -> `Null) ] in
      Ok (`Assoc fields)

let stop ~runtime ~sid =
  match State_store.read_session runtime sid with
  | Error e -> Error e
  | Ok (_, data) ->
      List.iter (fun (_, pid, alive) -> if alive then (try Unix.kill pid 15 with Unix.Unix_error _ -> ())) (live_pids data);
      let data = match data with `Assoc f -> `Assoc (("status", `String "stopped") :: List.remove_assoc "status" f) | _ -> data in
      State_store.write_session runtime sid data;
      Ok (Json_util.with_ok true (`Assoc [ ("stopped", `String sid) ]))
