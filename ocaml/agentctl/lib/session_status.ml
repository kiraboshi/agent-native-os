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
      let display = Json_util.int_default "display" data 0 in
      let cdp = Json_util.int_default "cdp_port" data 0 in
      let http = Json_util.int_default "http_port" data 0 in
      let pids =
        `Assoc (List.map (fun (k, pid, alive) -> (k, `Assoc [ ("pid", `Int pid); ("alive", `Bool alive) ])) (live_pids data))
      in
      let checks =
        `Assoc
          [
            ("xvfb_socket", `Bool (Sys.file_exists (Printf.sprintf "/tmp/.X11-unix/X%d" display)));
            ("cdp_port", `Bool (Exec.port_open ~host:"127.0.0.1" ~port:cdp));
            ("http_port", `Bool (Exec.port_open ~host:"127.0.0.1" ~port:http));
            ("cua_socket", `Bool (Sys.file_exists (Printf.sprintf "/tmp/agentctl-%s.sock" sid)));
            ("dbus_socket", `Bool (Sys.file_exists (Printf.sprintf "/tmp/agentctl-%s-dbus.sock" sid)));
          ]
      in
      Ok
        (`Assoc
           [
             ("id", `String sid);
             ("status", match Json_util.member "status" data with Some v -> v | None -> `Null);
             ("display", `Int display);
             ("cdp_port", `Int cdp);
             ("http_port", `Int http);
             ("screen", match Json_util.member "screen" data with Some v -> v | None -> `Null);
             ("network_mode", `String (Json_util.string_default "network_mode" data "host"));
             ("pids", pids);
             ("checks", checks);
           ])

let stop ~runtime ~sid =
  match State_store.read_session runtime sid with
  | Error e -> Error e
  | Ok (_, data) ->
      List.iter (fun (_, pid, alive) -> if alive then (try Unix.kill pid 15 with Unix.Unix_error _ -> ())) (live_pids data);
      let data = match data with `Assoc f -> `Assoc (("status", `String "stopped") :: List.remove_assoc "status" f) | _ -> data in
      State_store.write_session runtime sid data;
      Ok (Json_util.with_ok true (`Assoc [ ("stopped", `String sid) ]))
