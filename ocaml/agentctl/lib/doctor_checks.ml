(** Pure doctor session health classification contracts. *)

let required_session_processes = [ "xvfb"; "wm"; "http"; "dbus"; "chrome"; "cua" ]

let session_unhealthy ~status ~alive =
  status = "running" && not (List.for_all (fun k -> match List.assoc_opt k alive with Some v -> v | None -> false) required_session_processes)

let sessions_summary ~rows =
  let unhealthy = List.filter_map (fun (id, status, alive) -> if session_unhealthy ~status ~alive then Some id else None) rows in
  `Assoc [ ("ok", `Bool (unhealthy = [])); ("count", `Int (List.length rows)); ("unhealthy", `List (List.map (fun s -> `String s) unhealthy)) ]

let doctor_overall ~checks = List.for_all (fun (_, ok) -> ok) checks
let root_check ~uid = `Assoc [ ("ok", `Bool (uid = 0)); ("uid", `Int uid) ]
let systemd_unit_check ~present = `Assoc [ ("ok", `Bool present) ]
