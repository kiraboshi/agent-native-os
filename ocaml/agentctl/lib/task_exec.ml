(** Pure task/exec command contracts and session-task state. *)

let task_running_status status = status = "running" || status = "starting"

let task_should_exit ~status = not (task_running_status status)

let task_term_signal = "SIGTERM"

let exec_requires_running ~status =
  if status <> "running" then Error (Printf.sprintf "agentctl: session is %s, not running" status) else Ok ()

let exec_command argv =
  match argv with
  | "--" :: rest when rest <> [] -> Ok rest
  | [] -> Error "agentctl: exec requires a command after --"
  | xs -> Ok xs

let exec_response ~session ~exit ~stdout ~stderr ~sandbox ~network_mode =
  `Assoc
    [
      ("ok", `Bool (exit = 0));
      ("session", `String session);
      ("exit", `Int exit);
      ("stdout", `String stdout);
      ("stderr", `String stderr);
      ("sandbox", `Bool sandbox);
      ("network_mode", `String network_mode);
    ]

let timeout_response ~session ~timeout ~sandbox ~network_mode =
  `Assoc
    [
      ("ok", `Bool false);
      ("session", `String session);
      ("exit", `Int 124);
      ("stdout", `String "");
      ("stderr", `String (Printf.sprintf "timeout after %.1fs" timeout));
      ("sandbox", `Bool sandbox);
      ("network_mode", `String network_mode);
    ]

let task_event ~session ~status = `Assoc [ ("session", `String session); ("status", `String status) ]
