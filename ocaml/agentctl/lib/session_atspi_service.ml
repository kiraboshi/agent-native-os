(** P2 AT-SPI bus startup and readiness. *)

let find_binary name =
  let path = Option.value ~default:"/usr/bin:/bin" (Sys.getenv_opt "PATH") in
  String.split_on_char ':' path |> List.find_map (fun d -> let p = Filename.concat d name in if Sys.file_exists p && not (Sys.is_directory p) then Some p else None)

let bus_ready ~dbus_send =
  let rc, out, _ = Cell_provision_service.run_command (Array.of_list [ dbus_send; "--session"; "--dest=org.freedesktop.DBus"; "--type=method_call"; "--print-reply"; "/org/freedesktop/DBus"; "org.freedesktop.DBus.NameHasOwner"; "string:org.a11y.Bus" ]) in
  rc = 0 && (try ignore (Str.search_forward (Str.regexp_string "boolean true") (String.lowercase_ascii out) 0); true with Not_found -> false)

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

let start ~root ~sid =
  let runtime = Paths.runtime_of_root root in
  match State_store.read_session runtime sid with
  | Error e -> Json_util.error "no_such_session" e
  | Ok (_, data) ->
      let launcher = match find_binary "at-spi-bus-launcher" with Some p -> p | None -> "" in
      if launcher = "" then (
        let data = Session_state_updates.set_atspi false data in State_store.write_session runtime sid data;
        ignore (Audit_store.append_session_detail root sid ~event:"atspi_unavailable"(`Assoc [ ("reason", `String "at-spi-bus-launcher not found") ]));
        Json_util.with_ok true (`Assoc [ ("atspi", `Bool false) ]))
      else
        let env = base_env runtime sid data in
        let logdir = Filename.concat (State_store.session_dir runtime sid) "logs" in
        let pid = Host_executor.spawn_detached_env ~argv:[ launcher; "--launch-immediately" ] ~env ~log_path:(Filename.concat logdir "atspi.log") ~pidfile:(Filename.concat logdir "atspi.pid") in
        (match State_store.read_session runtime sid with Ok (_, d) -> ignore (Session_cgroup_service.add_pid ~data:d pid) | Error _ -> ());
        let dbus_send = Option.value ~default:"dbus-send" (find_binary "dbus-send") in
        let rec wait n = if bus_ready ~dbus_send then true else if n <= 0 then false else (Unix.sleepf 0.2; wait (n - 1)) in
        if wait 75 then (
          let data = update_pid runtime sid data "atspi" pid in
          let data = Session_state_updates.set_atspi true data in State_store.write_session runtime sid data;
          ignore (Audit_store.append_session_detail root sid ~event:"atspi_started"(`Assoc [ ("pid", `Int pid); ("launcher", `String launcher) ]));
          Json_util.with_ok true (`Assoc [ ("pid", `Int pid); ("atspi", `Bool true) ]))
        else (
          ignore (Session_stop_service.stop_group pid);
          let data = Session_state_updates.set_atspi false data in State_store.write_session runtime sid data;
          ignore (Audit_store.append_session_detail root sid ~event:"atspi_unavailable"(`Assoc [ ("reason", `String "AT-SPI bus did not register on the private session bus") ]));
          Json_util.with_ok true (`Assoc [ ("atspi", `Bool false) ]))
