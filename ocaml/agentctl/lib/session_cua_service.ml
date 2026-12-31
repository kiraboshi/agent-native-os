(** P2 CUA runtime startup and invocation helpers. *)

let find_binary name =
  let path = Option.value ~default:"/usr/bin:/bin" (Sys.getenv_opt "PATH") in
  String.split_on_char ':' path |> List.find_map (fun d -> let p = Filename.concat d name in if Sys.file_exists p && not (Sys.is_directory p) then Some p else None)

let cua_socket sid = Printf.sprintf "/tmp/agentctl-%s.sock" sid
let cua_browser_socket sid = Printf.sprintf "/tmp/agentctl-%s-browser.sock" sid
let cua_pidfile runtime sid = Filename.concat (Filename.concat (State_store.session_dir runtime sid) "logs") "cua.pid"

let write_manifest path j =
  let oc = open_out_gen [ Open_creat; Open_trunc; Open_wronly; Open_binary ] 0o644 path in
  output_string oc (Yojson.Safe.to_string j);
  close_out oc

let bounded_argv ~cua ~socket ~pidfile ~manifest =
  [ cua; "serve"; "--socket"; socket; "--pid-file"; pidfile; "--permission-mode"; "bounded"; "--capability-manifest"; manifest; "--approve-capability-manifest" ]

let standard_argv ~cua ~socket ~pidfile =
  [ cua; "serve"; "--socket"; socket; "--pid-file"; pidfile; "--permission-mode"; "standard"; "--grant"; "existing-profile" ]

let disable_telemetry ~cua ~env =
  let _ = env in
  let rc, _, _ = Cell_provision_service.run_command (Array.of_list [ cua; "telemetry"; "disable" ]) in
  ignore rc;
  let rc2, out, err = Cell_provision_service.run_command (Array.of_list [ cua; "telemetry"; "status" ]) in
  let text = String.lowercase_ascii (out ^ err) in
  rc2 = 0 && (String.contains text 'd' && (try ignore (Str.search_forward (Str.regexp_string "disabled") text 0); true with Not_found -> false))

let status_ok ~cua ~socket =
  let rc, _, _ = Cell_provision_service.run_command (Array.of_list [ cua; "status"; "--socket"; socket ]) in
  rc = 0

let list_windows ~cua ~socket =
  let rc, out, _ = Cell_provision_service.run_command (Array.of_list [ cua; "call"; "list_windows"; "{}"; "--socket"; socket ]) in
  if rc <> 0 then [] else
    try
      let j = Yojson.Safe.from_string (String.trim out) in
      match Json_util.member "windows" j with
      | Some (`List xs) -> List.filter_map (fun x -> Json_util.string_opt "app_name" x) xs
      | _ -> []
    with _ -> []

let update_pid runtime sid data name pid =
  match data with
  | `Assoc f ->
      let pids = match List.assoc_opt "pids" f with Some (`Assoc x) -> x | _ -> [] in
      let pids = (name, `Int pid) :: List.remove_assoc name pids in
      let data = `Assoc (("pids", `Assoc pids) :: List.remove_assoc "pids" f) in
      State_store.write_session runtime sid data;
      data
  | _ -> data

let base_env runtime sid data =
  let home = Filename.concat (State_store.session_dir runtime sid) "home" in
  let display = Printf.sprintf ":%d" (Json_util.int_default "display" data 98) in
  [ ("HOME", home); ("XDG_CONFIG_HOME", Filename.concat home ".config"); ("XDG_CACHE_HOME", Filename.concat home ".cache"); ("XDG_DATA_HOME", Filename.concat home ".local/share"); ("XDG_STATE_HOME", Filename.concat home ".local/state"); ("XDG_RUNTIME_DIR", Filename.concat home ".runtime"); ("DISPLAY", display) ]

let run ~root ~sid =
  let runtime = Paths.runtime_of_root root in
  match State_store.read_session runtime sid with
  | Error e -> Json_util.error "no_such_session" e
  | Ok (_, data) ->
      let cua = Option.value ~default:"cua-driver" (find_binary "cua-driver") in
      let socket = cua_socket sid in
      let browser_socket = cua_browser_socket sid in
      let env = base_env runtime sid data in
      let telemetry_ok = disable_telemetry ~cua ~env in
      if not telemetry_ok then ignore (Audit_store.append_session_detail root sid ~event:"cua_telemetry_failed"(`Assoc [ ("reason", `String "telemetry disable/status failed") ]));
      let pidfile = cua_pidfile runtime sid in
      let sdir = State_store.session_dir runtime sid in
      let logdir = Filename.concat sdir "logs" in
      let chrome_pid = match Json_util.member "pids" data with Some (`Assoc xs) -> (match List.assoc_opt "chrome" xs with Some (`Int p) -> p | _ -> 0) | _ -> 0 in
      let http_port = Json_util.int_default "http_port" data 18765 in
      let display = Json_util.int_default "display" data 98 in
      let window_id = match X11_window_service.run ~display ~pid:chrome_pid ~timeout:2.0 with Some w -> w | None -> 0 in
      let bp, dp = Session_cua_manifest.write_for_session ~session_dir:sdir ~origin:(Printf.sprintf "http://127.0.0.1:%d" http_port) ~pid:chrome_pid ~window_id in
      let bounded_ok =
        if window_id = 0 || Json_util.bool_default "atspi" data false = false then false
        else
          try
            let dp_pid = Host_executor.spawn_detached_env ~argv:(bounded_argv ~cua ~socket ~pidfile:(Filename.concat logdir "cua.pid") ~manifest:dp) ~env ~log_path:(Filename.concat logdir "cua.log") ~pidfile:(Filename.concat logdir "cua.pid") in
            ignore (Session_cgroup_service.add_pid ~data dp_pid);
            let bp_pid = Host_executor.spawn_detached_env ~argv:(bounded_argv ~cua ~socket:browser_socket ~pidfile:(Filename.concat logdir "cua-browser.pid") ~manifest:bp) ~env ~log_path:(Filename.concat logdir "cua-browser.log") ~pidfile:(Filename.concat logdir "cua-browser.pid") in
            ignore (Session_cgroup_service.add_pid ~data bp_pid);
            let wait_socket path =
              let rec loop n = if Sys.file_exists path then true else if n <= 0 then false else (Unix.sleepf 0.1; loop (n - 1)) in loop 100
            in
            if not (wait_socket socket && wait_socket browser_socket) then failwith "bounded CUA socket did not appear";
            if not (status_ok ~cua ~socket && status_ok ~cua ~socket:browser_socket) then failwith "bounded daemon status failed";
            let data = update_pid runtime sid data "cua" dp_pid in
            let data = update_pid runtime sid data "cua_browser" bp_pid in
            State_store.write_session runtime sid data;
            true
          with _ -> false
      in
      if bounded_ok then (
        let data = match State_store.read_session runtime sid with Ok (_, d) -> d | Error _ -> data in
        let data = match data with `Assoc f -> `Assoc (("cua_mode", `String "bounded") :: ("cua_window_id", `Int window_id) :: List.remove_assoc "cua_window_id" (List.remove_assoc "cua_mode" f)) | _ -> data in
        State_store.write_session runtime sid data;
        ignore (Audit_store.append_session_detail root sid ~event:"cua_started"(`Assoc [ ("permission_mode", `String "bounded"); ("window_id", `Int window_id); ("socket", `String socket); ("browser_socket", `String browser_socket); ("browser_manifest", `String bp); ("desktop_manifest", `String dp) ]));
        Json_util.with_ok true (`Assoc [ ("socket", `String socket); ("browser_socket", `String browser_socket); ("cua_mode", `String "bounded"); ("window_id", `Int window_id) ]))
      else if Json_util.bool_default "fail_closed" data false then
        Json_util.error "cua_bounded_unavailable" "bounded CUA runtimes unavailable; refusing weaker standard daemon"
      else (
        ignore (Audit_store.append_session_detail root sid ~event:"cua_bounded_failed"(`Assoc [ ("reason", `String "bounded runtime unavailable") ]));
        let pid = Host_executor.spawn_detached_env ~argv:(standard_argv ~cua ~socket ~pidfile) ~env ~log_path:(Filename.concat logdir "cua.log") ~pidfile in
        ignore (Session_cgroup_service.add_pid ~data pid);
        let rec wait_socket n = if Sys.file_exists socket then true else if n <= 0 then false else (Unix.sleepf 0.1; wait_socket (n - 1)) in
        if not (wait_socket 150) then failwith "CUA daemon socket did not appear";
        if not (status_ok ~cua ~socket) then failwith "Cua Driver status failed";
        let data = update_pid runtime sid data "cua" pid in
        let data = match data with `Assoc f -> `Assoc (("cua_mode", `String "standard") :: List.remove_assoc "cua_mode" f) | _ -> data in
        State_store.write_session runtime sid data;
        ignore (Audit_store.append_session_detail root sid ~event:"cua_started"(`Assoc [ ("pid", `Int pid); ("socket", `String socket); ("permission_mode", `String "standard"); ("grant", `String "existing-profile"); ("bounded_manifest_artifact", `String bp) ]));
        Json_util.with_ok true (`Assoc [ ("pid", `Int pid); ("socket", `String socket); ("cua_mode", `String "standard") ]))
