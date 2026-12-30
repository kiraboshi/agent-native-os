(** P2 real session stop/cleanup service. *)

let stop_group pid =
  if pid <= 0 then true
  else if not (Host_executor.pid_alive pid) then true
  else (
    (try Unix.kill pid Sys.sigterm with _ -> ());
    let deadline = Unix.gettimeofday () +. 5.0 in
    while Host_executor.pid_alive pid && Unix.gettimeofday () < deadline do Unix.sleepf 0.05 done;
    if Host_executor.pid_alive pid then (try Unix.kill pid Sys.sigkill with _ -> ());
    not (Host_executor.pid_alive pid))

let cleanup_paths sid =
  let files = [
    Printf.sprintf "/tmp/agentctl-%s.sock" sid;
    Printf.sprintf "/tmp/agentctl-%s.sock.lock" sid;
    Printf.sprintf "/tmp/agentctl-%s-browser.sock" sid;
    Printf.sprintf "/tmp/agentctl-%s-browser.sock.lock" sid;
    Printf.sprintf "/tmp/agentctl-%s-dbus.sock" sid;
    Printf.sprintf "/tmp/agentctl-%s-dbus.sock.lock" sid;
    Printf.sprintf "/tmp/agentctl-%s-tmp" sid;
  ] in
  List.iter (fun p -> try if Sys.file_exists p then if Sys.is_directory p then Unix.rmdir p else Unix.unlink p with _ -> ()) files

let run ~root ~sid =
  let runtime = Filename.concat root "runtime" in
  match State_store.read_session runtime sid with
  | Error e -> Json_util.error "no_such_session" e
  | Ok (_, data) ->
      let pids = match Json_util.member "pids" data with Some (`Assoc xs) -> xs | _ -> [] in
      let names = [ "cua_browser"; "cua"; "chrome"; "wm"; "http"; "atspi"; "dbus"; "xvfb"; "netns" ] in
      let foreign = ref [] in
      List.iter (fun name -> match List.assoc_opt name pids with Some (`Int pid) -> if not (stop_group pid) && Host_executor.pid_alive pid then foreign := (name ^ ":" ^ string_of_int pid) :: !foreign | _ -> ()) names;
      cleanup_paths sid;
      let data = match data with `Assoc f -> `Assoc (("status", `String "stopped") :: ("stopped_at", `String (Json_util.now_iso ())) :: List.remove_assoc "status" (List.remove_assoc "stopped_at" f)) | _ -> data in
      State_store.write_session runtime sid data;
      ignore (Audit_store.append_cell root sid ~action:"session_stopped" ~detail:(`Assoc [ ("pids", match Json_util.member "pids" data with Some v -> v | None -> `Assoc []) ]));
      Json_util.with_ok true (`Assoc [ ("session", `String sid); ("status", `String "stopped"); ("foreign", `List (List.map (fun s -> `String s) !foreign)) ])
