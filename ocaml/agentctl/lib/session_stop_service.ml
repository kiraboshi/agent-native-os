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
  let runtime = Paths.runtime_of_root root in
  match State_store.read_session runtime sid with
  | Error e -> Json_util.error "no_such_session" e
  | Ok (_, data0) ->
      let data = ref data0 in
      let pids = match Json_util.member "pids" !data with Some (`Assoc xs) -> xs | _ -> [] in
      let names = [ "cua_browser"; "cua"; "chrome"; "wm"; "http"; "atspi"; "dbus"; "xvfb"; "netns" ] in
      let foreign = ref [] in
      List.iter (fun name -> match List.assoc_opt name pids with Some (`Int pid) -> if not (stop_group pid) && Host_executor.pid_alive pid then foreign := (name ^ ":" ^ string_of_int pid) :: !foreign | _ -> ()) names;
      cleanup_paths sid;
      let cg = match Json_util.member "cgroup" !data with Some (`Assoc f) -> (match List.assoc_opt "enabled" f, List.assoc_opt "path" f with Some (`Bool true), Some (`String p) when Sys.file_exists p && Sys.is_directory p -> Some p | _ -> None) | _ -> None in
      (match cg with
      | Some p ->
          (try
             Unix.rmdir p;
             ignore (Audit_store.append_session_detail root sid ~event:"cgroup_removed" (`Assoc [ ("path", `String p) ]));
             let rec_ = Session_stop_processes.stopped_cgroup_record ~path:p in
             data := (match !data with `Assoc f -> `Assoc (("cgroup", rec_) :: List.remove_assoc "cgroup" f) | _ -> !data)
           with e -> ignore (Audit_store.append_session_detail root sid ~event:"cgroup_remove_failed" (`Assoc [ ("path", `String p); ("error", `String (Printexc.to_string e)) ])))
      | None -> ());
      let data = !data in
      let data = match data with `Assoc f -> `Assoc (("status", `String "stopped") :: ("stopped_at", `String (Json_util.now_iso ())) :: List.remove_assoc "status" (List.remove_assoc "stopped_at" f)) | _ -> data in
      State_store.write_session runtime sid data;
      ignore (Audit_store.append_session_detail root sid ~event:"session_stopped"(`Assoc [ ("pids", match Json_util.member "pids" data with Some v -> v | None -> `Assoc []) ]));
      Json_util.with_ok true (`Assoc [ ("session", `String sid); ("status", `String "stopped"); ("foreign", `List (List.map (fun s -> `String s) !foreign)) ])
