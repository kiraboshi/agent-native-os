(** P2 real desktop session startup service. *)

let find_binary name =
  let path = Option.value ~default:"/usr/bin:/bin" (Sys.getenv_opt "PATH") in
  String.split_on_char ':' path |> List.find_map (fun d -> let p = Filename.concat d name in if Sys.file_exists p && not (Sys.is_directory p) then Some p else None)

let session_dir runtime sid = State_store.session_dir runtime sid
let logs_dir runtime sid = Filename.concat (session_dir runtime sid) "logs"
let home_dir runtime sid = Filename.concat (session_dir runtime sid) "home"
let pidfile runtime sid name = Filename.concat (logs_dir runtime sid) (name ^ ".pid")

let base_env runtime sid data = Session_env_service.base_env ~runtime ~sid ~data

let spawn ~data ~runtime ~sid ~name ~argv ~env ~wait_port =
  let log = Filename.concat (logs_dir runtime sid) (name ^ ".log") in
  let pid = Host_executor.spawn_detached_env ~argv ~env ~log_path:log ~pidfile:(pidfile runtime sid name) in
  ignore (Session_cgroup_service.add_pid ~data pid);
  let ok = match wait_port with None -> true | Some p -> Host_executor.wait_port ~port:p ~secs:20.0 () in
  if not ok then failwith (Printf.sprintf "%s did not become ready" name)
  else pid

let update_pid runtime sid data name pid =
  match data with
  | `Assoc f ->
      let pids = match List.assoc_opt "pids" f with Some (`Assoc x) -> x | _ -> [] in
      let pids = (name, `Int pid) :: List.remove_assoc name pids in
      let data = `Assoc (("pids", `Assoc pids) :: List.remove_assoc "pids" f) in
      State_store.write_session runtime sid data;
      data
  | _ -> data

let run ~root ~sid =
  let runtime = Paths.runtime_of_root root in
  match State_store.read_session runtime sid with
  | Error e -> Json_util.error "no_such_session" e
  | Ok (_, data) ->
      (match Paths.assert_sun_len (Session_cua_service.cua_socket sid), Paths.assert_sun_len (Session_cua_service.cua_browser_socket sid) with
      | Error e, _ -> Json_util.error "session_error" e
      | _, Error e -> Json_util.error "session_error" e
      | Ok (), Ok () ->
      (try
         let required = Session_start_contract.required_processes ~network_mode:(Json_util.string_default "network_mode" data "host") ~atspi:(Json_util.bool_default "atspi" data false) ~cua_mode:(Json_util.string_default "cua_mode" data "standard") in
         let pids = match Json_util.member "pids" data with Some (`Assoc xs) -> xs | _ -> [] in
         let alive = List.for_all (fun k -> match List.assoc_opt k pids with Some (`Int pid) -> Host_executor.pid_alive pid | _ -> false) required in
         if Session_start_contract.already_running ~status:(Json_util.string_default "status" data "") ~alive then
           Json_util.with_ok true (`Assoc [ ("session", `String sid); ("status", `String "running"); ("already_running", `Bool true) ])
         else (
         (match Json_util.member "service_account" data with Some (`String _) -> (match Session_ownership_service.setup ~runtime ~sid with Ok _ -> () | Error _ -> ()) | _ -> ());
         let tmp = Session_paths.tmp_dir sid in
         State_store.rec_mkdir tmp;
         (try Unix.chmod tmp 0o700 with _ -> ());
         (match Json_util.member "service_account" data with
          | Some (`String name) when name <> "" ->
              (match Session_credentials_service.lookup ~name with Ok (uid, gid) -> (try Unix.chown tmp uid gid with _ -> ()) | Error _ -> ())
          | _ -> ());
         let data = match data with `Assoc f -> `Assoc (("status", `String "starting") :: List.remove_assoc "status" f) | _ -> data in
         State_store.write_session runtime sid data;
         let data, _cg = Session_cgroup_service.ensure ~root ~sid ~data in
         State_store.write_session runtime sid data;
         (match Json_util.member "pids" data with
          | Some (`Assoc xs) -> List.iter (fun (_, v) -> match v with `Int p -> ignore (Session_cgroup_service.add_pid ~data p) | _ -> ()) xs
          | _ -> ());
         let display = Json_util.int_default "display" data 98 in
         let http = Json_util.int_default "http_port" data 18765 in
         let cdp = Json_util.int_default "cdp_port" data 9225 in
         let env = base_env runtime sid data in
         let sdir = session_dir runtime sid in
         State_store.rec_mkdir (logs_dir runtime sid);
         let xauth = Session_paths.xauthority sdir in
         State_store.rec_mkdir (Filename.dirname xauth);
         let cookie = String.sub (Digest.to_hex (Digest.string (string_of_float (Unix.gettimeofday ())))) 0 16 in
         let oc = open_out xauth in output_string oc cookie; close_out oc; Unix.chmod xauth 0o600;
         let xauth_bin = Option.value ~default:"xauth" (find_binary "xauth") in
         ignore (Cell_provision_service.run_command [| xauth_bin; "-f"; xauth; "add"; Printf.sprintf ":%d" display; "."; cookie |]);
         List.iter (fun p -> try if Sys.file_exists p then Unix.unlink p with _ -> ()) (Session_start_contract.stale_x_socket_paths ~display);
         let xvfb = Option.value ~default:"Xvfb" (find_binary "Xvfb") in
         let dbus_bin = Option.value ~default:"dbus-daemon" (find_binary "dbus-daemon") in
         let dbus_sock = Printf.sprintf "/tmp/agentctl-%s-dbus.sock" sid in
         let pid_alive_name data name =
           match Json_util.member "pids" data with
           | Some (`Assoc xs) -> (match List.assoc_opt name xs with Some (`Int pid) -> Host_executor.pid_alive pid | _ -> false)
           | _ -> false
         in
         let data =
           if pid_alive_name data "netns" then data
           else match Session_netns_service.start ~runtime ~sid data with
             | Some npid ->
                 let data = update_pid runtime sid data "netns" npid in
                 ignore (Audit_store.append_session_detail root sid ~event:"network_isolated" (`Assoc [ ("pid", `Int npid); ("namespace", `String (Printf.sprintf "/proc/%d/ns/net" npid)); ("mode", `String "isolated"); ("loopback", `Bool true) ]));
                 data
             | None -> data
         in
         let data =
           if pid_alive_name data "dbus" then data
           else (
             let pid = spawn ~data ~runtime ~sid ~name:"dbus" ~argv:(Session_isolation_service.wrap ~session_dir:sdir ~data ~cmd:[ dbus_bin; "--address"; "unix:path=" ^ dbus_sock; "--nofork"; "--nopidfile"; "--session" ]) ~env ~wait_port:None in
             let data = update_pid runtime sid data "dbus" pid in
             ignore (Audit_store.append_session_detail root sid ~event:"dbus_started" (`Assoc [ ("pid", `Int pid); ("socket", `String dbus_sock) ]));
             data)
         in
         let egress = Session_egress_service.apply ~data in
         (match egress with
         | `Assoc fields ->
             let keep = List.filter (fun (k, _) -> k = "applied" || k = "mode" || k = "returncode" || k = "stderr") fields in
             ignore (Audit_store.append_session_detail root sid ~event:"egress_policy" (`Assoc keep))
         | _ -> ());
         let xvfb_cmd = [ xvfb; Printf.sprintf ":%d" display; "-screen"; "0"; "1280x800x24"; "-auth"; xauth; "-nolisten"; "tcp"; "-noreset" ] in
         let data =
           if pid_alive_name data "xvfb" && Sys.file_exists (Printf.sprintf "/tmp/.X11-unix/X%d" display) then data
           else (
             let pid = spawn ~data ~runtime ~sid ~name:"xvfb" ~argv:(Session_isolation_service.wrap ~session_dir:sdir ~data ~cmd:xvfb_cmd) ~env ~wait_port:None in
             let data = update_pid runtime sid data "xvfb" pid in
             ignore (Audit_store.append_session_detail root sid ~event:"xvfb_started" (`Assoc [ ("pid", `Int pid); ("display", `String (Printf.sprintf ":%d" display)); ("screen", `String "1280x800x24"); ("xauthority", `String xauth) ]));
             data)
         in
         let http_bin = Option.value ~default:"python3" (find_binary "python3") in
         let www = Option.value ~default:(Filename.concat sdir "www") (Sys.getenv_opt "AGENTCTL_WWW_DIR") in
         State_store.rec_mkdir www;
         let data =
           if pid_alive_name data "http" then data
           else (
             let pid = spawn ~data ~runtime ~sid ~name:"http" ~argv:(Session_isolation_service.wrap ~session_dir:sdir ~data ~cmd:[ http_bin; "-m"; "http.server"; string_of_int http; "--bind"; "127.0.0.1"; "--directory"; www ]) ~env ~wait_port:(Some http) in
             let data = update_pid runtime sid data "http" pid in
             ignore (Audit_store.append_session_detail root sid ~event:"http_started" (`Assoc [ ("pid", `Int pid); ("port", `Int http); ("root", `String www) ]));
             data)
         in
         let wm = Option.value ~default:"xfwm4" (find_binary "xfwm4") in
         let data =
           if pid_alive_name data "wm" then data
           else (
             let pid = spawn ~data ~runtime ~sid ~name:"wm" ~argv:(Session_isolation_service.wrap ~session_dir:sdir ~data ~cmd:[ wm; "--compositor=off"; Printf.sprintf "--display=:%d" display ]) ~env ~wait_port:None in
             let data = update_pid runtime sid data "wm" pid in
             ignore (Audit_store.append_session_detail root sid ~event:"wm_started" (`Assoc [ ("pid", `Int pid); ("wm", `String wm); ("display", `String (Printf.sprintf ":%d" display)) ]));
             data)
         in
         let data =
           if pid_alive_name data "atspi" then data
           else
             match Session_atspi_service.start ~root ~sid with
             | _ -> (match State_store.read_session runtime sid with Ok (_, d) -> d | Error _ -> data)
         in
         let chrome = Option.value ~default:"chromium" (find_binary "chromium") in
         let profile = Filename.concat sdir "chrome-profile" in
         State_store.rec_mkdir profile;
         let chrome_cmd = [ chrome; "--no-sandbox"; "--disable-dev-shm-usage"; "--disable-gpu"; "--force-renderer-accessibility"; "--password-store=basic"; "--no-first-run"; "--no-default-browser-check"; "--user-data-dir=" ^ profile; Printf.sprintf "--remote-debugging-port=%d" cdp; "--remote-debugging-address=127.0.0.1"; Printf.sprintf "http://127.0.0.1:%d/index.html" http ] in
         let data =
           if pid_alive_name data "chrome" then data
           else (
             let pid = spawn ~data ~runtime ~sid ~name:"chrome" ~argv:(Session_isolation_service.wrap ~session_dir:sdir ~data ~cmd:chrome_cmd) ~env ~wait_port:(Some cdp) in
             let data = update_pid runtime sid data "chrome" pid in
             ignore (Audit_store.append_session_detail root sid ~event:"chrome_started" (`Assoc [ ("pid", `Int pid); ("user_data_dir", `String profile); ("cdp_port", `Int cdp); ("version", `Null) ]));
             data)
         in
         let cua_ready = pid_alive_name data "cua" && (Json_util.string_default "cua_mode" data "standard" <> "bounded" || pid_alive_name data "cua_browser") in
         let cua =
           if cua_ready then Json_util.with_ok true (`Assoc [ ("already_running", `Bool true); ("cua_mode", `String (Json_util.string_default "cua_mode" data "standard")) ])
           else Session_cua_service.run ~root ~sid
         in
         if not (Json_util.bool_default "ok" cua false) && Json_util.bool_default "fail_closed" data false then failwith (Json_util.string_default "error" cua "CUA startup failed");
         let data = match State_store.read_session runtime sid with Ok (_, d) -> d | Error _ -> data in
         let cua_bin = Option.value ~default:"cua-driver" (find_binary "cua-driver") in
         let cua_sock = Session_cua_service.cua_socket sid in
         let rec wait_window n =
           if n <= 0 then false
           else if Session_start_contract.chrome_window_visible ~app_names:(Session_cua_service.list_windows ~cua:cua_bin ~socket:cua_sock) then true
           else (Unix.sleepf 0.2; wait_window (n - 1))
         in
         ignore (wait_window 100);
         let data = match data with `Assoc f -> `Assoc (("status", `String "running") :: List.remove_assoc "status" f) | _ -> data in
         State_store.write_session runtime sid data;
         ignore (Audit_store.append_session_detail root sid ~event:"session_started" (`Assoc [ ("pids", match Json_util.member "pids" data with Some v -> v | None -> `Assoc []) ]));
         Json_util.with_ok true (`Assoc [ ("session", `String sid); ("status", `String "running"); ("pids", (match Json_util.member "pids" data with Some v -> v | None -> `Assoc [])) ]))
       with Failure e ->
         (match State_store.read_session runtime sid with
          | Ok (_, d) ->
              let d = match d with `Assoc f -> `Assoc (("status", `String "failed") :: List.remove_assoc "status" f) | _ -> d in
              State_store.write_session runtime sid d;
              ignore (Session_stop_service.run ~root ~sid)
          | Error _ -> ());
         Json_util.error "session_start_failed" e)
      )
