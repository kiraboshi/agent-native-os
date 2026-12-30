(** P2 AT-SPI bus startup and readiness. *)

let find_binary name =
  let path = Option.value ~default:"/usr/bin:/bin" (Sys.getenv_opt "PATH") in
  String.split_on_char ':' path |> List.find_map (fun d -> let p = Filename.concat d name in if Sys.file_exists p && not (Sys.is_directory p) then Some p else None)

let bus_ready ~dbus_send =
  let rc, out, _ = Cell_provision_service.run_command (Array.of_list [ dbus_send; "--session"; "--dest=org.freedesktop.DBus"; "--type=method_call"; "--print-reply"; "/org/freedesktop/DBus"; "org.freedesktop.DBus.NameHasOwner"; "string:org.a11y.Bus" ]) in
  rc = 0 && (try ignore (Str.search_forward (Str.regexp_string "boolean true") (String.lowercase_ascii out) 0); true with Not_found -> false)

let start ~root ~sid =
  let runtime = Filename.concat root "runtime" in
  match State_store.read_session runtime sid with
  | Error e -> Json_util.error "no_such_session" e
  | Ok (_, data) ->
      let launcher = match find_binary "at-spi-bus-launcher" with Some p -> p | None -> "" in
      if launcher = "" then (
        let data = Session_state_updates.set_atspi false data in State_store.write_session runtime sid data;
        ignore (Audit_store.append_cell root sid ~action:"atspi_unavailable" ~detail:(`Assoc [ ("reason", `String "at-spi-bus-launcher not found") ]));
        Json_util.with_ok true (`Assoc [ ("atspi", `Bool false) ]))
      else
        let env = Session_start_service.base_env runtime sid data in
        let logdir = Filename.concat (State_store.session_dir runtime sid) "logs" in
        let pid = Host_executor.spawn_detached_env ~argv:[ launcher; "--launch-immediately" ] ~env ~log_path:(Filename.concat logdir "atspi.log") ~pidfile:(Filename.concat logdir "atspi.pid") in
        let dbus_send = Option.value ~default:"dbus-send" (find_binary "dbus-send") in
        let rec wait n = if bus_ready ~dbus_send then true else if n <= 0 then false else (Unix.sleepf 0.2; wait (n - 1)) in
        if wait 75 then (
          let data = Session_start_service.update_pid runtime sid data "atspi" pid in
          let data = Session_state_updates.set_atspi true data in State_store.write_session runtime sid data;
          ignore (Audit_store.append_cell root sid ~action:"atspi_started" ~detail:(`Assoc [ ("pid", `Int pid); ("launcher", `String launcher) ]));
          Json_util.with_ok true (`Assoc [ ("pid", `Int pid); ("atspi", `Bool true) ]))
        else (
          ignore (Session_stop_service.stop_group pid);
          let data = Session_state_updates.set_atspi false data in State_store.write_session runtime sid data;
          ignore (Audit_store.append_cell root sid ~action:"atspi_unavailable" ~detail:(`Assoc [ ("reason", `String "AT-SPI bus did not register on the private session bus") ]));
          Json_util.with_ok true (`Assoc [ ("atspi", `Bool false) ]))
