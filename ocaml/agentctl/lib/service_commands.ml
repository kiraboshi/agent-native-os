(** Pure argv builders for session desktop services. *)

let xvfb ~xvfb ~display ~screen ~xauthority =
  [ xvfb; display; "-screen"; "0"; screen; "-auth"; xauthority; "-nolisten"; "tcp"; "-noreset" ]

let wm ~wm ~display = [ wm; "--compositor=off"; "--display=" ^ display ]
let http ~python ~port ~www_dir = [ python; "-m"; "http.server"; string_of_int port; "--bind"; "127.0.0.1"; "--directory"; www_dir ]

let dbus ~dbus_daemon ~socket ~config =
  [ dbus_daemon ]
  @ (match config with Some c -> [ "--config-file=" ^ c ] | None -> [ "--session" ])
  @ [ "--address"; "unix:path=" ^ socket; "--nofork"; "--nopidfile" ]

let atspi ~launcher = [ launcher; "--launch-immediately" ]
let mcookie ~mcookie = [ mcookie ]
let xauth ~xauth ~auth ~display ~cookie = [ xauth; "-f"; auth; "add"; display; "."; cookie ]

let chrome ~chrome ~display ~profile ~cdp_port ~user_agent =
  [ chrome; "--no-first-run"; "--no-default-browser-check"; "--disable-dev-shm-usage";
    "--disable-gpu"; "--disable-background-networking"; "--disable-sync";
    "--remote-debugging-address=127.0.0.1"; "--remote-debugging-port=" ^ string_of_int cdp_port;
    "--user-data-dir=" ^ profile; "--window-size=1280,800"; "--display=" ^ display;
    "--user-agent=" ^ user_agent ]

let cua ~cua_driver ~socket ~permission_mode ~manifest =
  [ cua_driver; "--socket"; socket; "--permission-mode"; permission_mode; "--manifest"; manifest ]

let python_child ~python = python
