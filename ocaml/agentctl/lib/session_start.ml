(** Pure session-start and cgroup preflight decisions. *)

let cgroup_defaults ~(pids : int) ~(memory_mb : int) ~(cpus : int) =
  [
    ("pids.max", string_of_int pids);
    ("memory.max", string_of_int memory_mb ^ "M");
    ("cpu.max", Printf.sprintf "%d 100000" (cpus * 100000));
  ]

let cgroup_limits ~controllers defaults =
  List.map
    (fun (name, value) ->
      let controller = match String.index_opt name '.' with Some i -> String.sub name 0 i | None -> name in
      let applied = List.mem controller controllers in
      let fields = [ ("value", `String value); ("applied", `Bool applied) ] @ (if applied then [] else [ ("error", `String "controller not delegated") ]) in
      (name, `Assoc fields))
    defaults

let cgroup_record ~enabled ~path ~parent ~controllers ~limits =
  `Assoc
    [
      ("enabled", `Bool enabled);
      ("path", `String path);
      ("parent", `String parent);
      ("controllers", `List (List.map (fun c -> `String c) controllers));
      ("limits", `Assoc limits);
    ]

let cgroup_unavailable reason = `Assoc [ ("enabled", `Bool false); ("reason", `String reason) ]

let session_required_processes ~network_mode ~atspi ~cua_mode =
  let base = [ "xvfb"; "wm"; "http"; "dbus"; "chrome"; "cua" ] in
  let base = if network_mode = "isolated" then base @ [ "netns" ] else base in
  let base = if atspi then base @ [ "atspi" ] else base in
  if cua_mode = "bounded" then base @ [ "cua_browser" ] else base

let start_already_running ~status ~pids ~required =
  status = "running" && List.for_all (fun k -> match List.assoc_opt k pids with Some pid -> Exec.pid_alive pid | None -> false) required

let session_start_error = function
  | "already" -> "session already running"
  | _ -> "session start failed"

let isolate_holder_argv ~unshare ~sleep = [ unshare; "--net"; "--"; sleep; "infinity" ]
let loopback_argv ~nsenter ~ip ~pid = [ nsenter; Printf.sprintf "--net=/proc/%d/ns/net" pid; ip; "link"; "set"; "lo"; "up" ]
