(** P2 DSH start/stop service, using the supervisor control channel when alive. *)

let port_of_cell cell = if Cell_isolation_service.active ~cell then 30 + 3080 else Cell_lifecycle_service.port_of_cell cell "dsh_web" 3080
let profile_of_cell cell = match Json_util.member "dsh" cell with Some d -> Json_util.string_default "profile" d "cell" | None -> "cell"

let start ~root ~cell_id =
  match State_store.read_cell root cell_id with
  | Error e -> Json_util.error "no_such_cell" e
  | Ok cell ->
      let port = port_of_cell cell in
      let profile = profile_of_cell cell in
      let bin = try Cell_lifecycle_service.dsh_binary () with _ -> "dsh" in
      let cmd = [ bin; "--profile"; profile; "--port"; string_of_int port; "--no-open" ] in
      let env = Cell_lifecycle_service.base_env ~root ~cell_id ~cell in
      let pid =
        if Supervisor_service.supervisor_alive ~root cell_id then (
          if Supervisor_service.add ~root ~cell_id ~name:"dsh" ~cmd ~env:(Some env) then
            (match State_store.read_file (Filename.concat (Cell_lifecycle_service.run_dir ~root cell_id) "dsh.pid") with Some s -> (try int_of_string (String.trim s) with _ -> 0) | None -> 0)
          else 0)
        else
          Host_executor.spawn_detached_env ~argv:(Cell_isolation_service.wrap ~cell_id ~cell cmd) ~env ~log_path:(Cell_lifecycle_service.logfile ~root cell_id "dsh") ~pidfile:(Cell_lifecycle_service.pidfile ~root cell_id "dsh")
      in
      let ok =
        if Cell_isolation_service.active ~cell then
          let deadline = Unix.gettimeofday () +. 30.0 in
          let rec loop () =
            if Cell_probe_service.port_open ~root ~cell_id ~port ~host:"127.0.0.1" ~timeout:0.5 then true
            else if Unix.gettimeofday () >= deadline then false
            else (Unix.sleepf 0.25; loop ())
          in
          loop ()
        else Host_executor.wait_port ~port ~secs:30.0 ()
      in
      if not ok then
        Dsh_start_contract.boot_failed ~pid:(if pid > 0 then Some pid else None) ~port ~timeout:30
      else (
        let updated = match cell with `Assoc f -> let d = match List.assoc_opt "dsh" f with Some (`Assoc x) -> x | _ -> [] in `Assoc (("dsh", `Assoc (("pid", `Int pid) :: List.remove_assoc "pid" d)) :: List.remove_assoc "dsh" f) | _ -> cell in
        State_store.write_cell root cell_id updated;
        ignore (Audit_store.append_cell root cell_id ~action:"dsh.start" ~detail:(`Assoc [ ("pid", `Int pid); ("port", `Int port) ]));
        Json_util.with_ok true (`Assoc [ ("pid", `Int pid); ("port", `Int port) ]))

let stop ~root ~cell_id =
  match State_store.read_cell root cell_id with
  | Error e -> Json_util.error "no_such_cell" e
  | Ok _cell ->
      let pidfile = Cell_lifecycle_service.pidfile ~root cell_id "dsh" in
      let stopped = match State_store.read_file pidfile with Some s -> int_of_string_opt (String.trim s) | None -> None in
      (match stopped with
      | Some _ when Supervisor_service.supervisor_alive ~root cell_id -> ignore (Supervisor_service.stop ~root ~cell_id ~name:"dsh")
      | Some pid -> ignore (Host_executor.stop_pid ~pid ~secs:10.0 ())
      | None -> if Supervisor_service.supervisor_alive ~root cell_id then ignore (Supervisor_service.stop ~root ~cell_id ~name:"dsh"));
      (try Unix.unlink pidfile with _ -> ());
      ignore (Audit_store.append_cell root cell_id ~action:"dsh.stop" ~detail:(`Assoc [ ("pid", match stopped with Some p -> `Int p | None -> `Null) ]));
      Json_util.with_ok true (`Assoc [ ("stopped", match stopped with Some p -> `Int p | None -> `Null) ])
