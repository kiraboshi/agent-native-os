(** Pure session-start required-process and failure contracts. *)

let base_required = [ "xvfb"; "wm"; "http"; "dbus"; "chrome"; "cua" ]
let required_processes ~network_mode ~atspi ~cua_mode =
  let r = base_required in
  let r = if network_mode = "isolated" then r @ [ "netns" ] else r in
  let r = if atspi then r @ [ "atspi" ] else r in
  if cua_mode = "bounded" then r @ [ "cua_browser" ] else r

let already_running ~status ~alive = status = "running" && alive
let restart_status = "starting"
let failed_status = "failed"
let running_status = "running"
let start_exception_cleanup = true
let cleanup_on_failure ~failed = if failed then [ "stop_session_processes" ] else []
let missing_bwrap_error ~path = Printf.sprintf "agentctl: sandbox requested but bubblewrap is missing at %s" path
let chrome_window_visible ~app_names = List.exists (fun name -> String.length name >= 5 && String.lowercase_ascii (String.sub name 0 5) = "chrom") app_names
let stale_x_socket_paths ~display = [ Printf.sprintf "/tmp/.X11-unix/X%d" display; Printf.sprintf "/tmp/.X%d-lock" display ]
let cua_ready ~cua_alive ~cua_mode ~cua_browser_alive = cua_alive && (cua_mode <> "bounded" || cua_browser_alive)
