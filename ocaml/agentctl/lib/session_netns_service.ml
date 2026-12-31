(** P2 isolated session network namespace holder and loopback setup. *)

let find_binary name =
  let path = Option.value ~default:"/usr/bin:/bin" (Sys.getenv_opt "PATH") in
  String.split_on_char ':' path |> List.find_map (fun d -> let p = Filename.concat d name in if Sys.file_exists p && not (Sys.is_directory p) then Some p else None)

let ns_path pid = Printf.sprintf "/proc/%d/ns/net" pid

let start ~runtime ~sid data =
  if Json_util.string_default "network_mode" data "host" <> "isolated" then None
  else
    let existing = match Json_util.member "pids" data with Some (`Assoc xs) -> (match List.assoc_opt "netns" xs with Some (`Int p) -> Some p | _ -> None) | _ -> None in
    match existing with
    | Some p when Host_executor.pid_alive p && Sys.file_exists (ns_path p) -> Some p
    | _ ->
        let unshare = Option.value ~default:"unshare" (find_binary "unshare") in
        let nsenter = Option.value ~default:"nsenter" (find_binary "nsenter") in
        let ip = Option.value ~default:"ip" (find_binary "ip") in
        let sleep = Option.value ~default:"sleep" (find_binary "sleep") in
        let log = Filename.concat (Filename.concat (State_store.session_dir runtime sid) "logs") "netns.log" in
        let pidfile = Filename.concat (Filename.concat (State_store.session_dir runtime sid) "logs") "netns.pid" in
        let pid = Host_executor.spawn_detached_env ~argv:[ unshare; "--net"; "--"; sleep; "infinity" ] ~env:[ ("PATH", "/usr/bin:/bin"); ("LANG", "C.UTF-8") ] ~log_path:log ~pidfile in
        ignore (Session_cgroup_service.add_pid ~data pid);
        let rec wait n =
          if Sys.file_exists (ns_path pid) then true else if n <= 0 then false else (Unix.sleepf 0.1; wait (n - 1))
        in
        if not (wait 100) then (ignore (Host_executor.stop_pid ~pid ~secs:2.0 ()); failwith "network namespace holder failed to start");
        let rc, _, _ = Cell_provision_service.run_command [| nsenter; "--net=" ^ ns_path pid; ip; "link"; "set"; "lo"; "up" |] in
        if rc <> 0 then (ignore (Host_executor.stop_pid ~pid ~secs:2.0 ()); failwith "could not bring up loopback in session netns");
        Some pid
