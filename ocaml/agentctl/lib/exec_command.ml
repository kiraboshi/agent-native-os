(** Pure session exec command response and timeout contracts. *)

let strip_separator cmd = match cmd with "--" :: rest -> rest | _ -> cmd
let missing_command_error = "agentctl: exec requires a command after --"
let not_running_error ~session ~status = Printf.sprintf "agentctl: session %s is %s, not running" session status
let timeout_exit = 124
let timeout_stderr ~timeout = Printf.sprintf "timeout after %ss" timeout
let response ~session ~exit ~stdout ~stderr ~sandbox ~network_mode =
  `Assoc
    [
      ("ok", `Bool (exit = 0)); ("session", `String session); ("exit", `Int exit); ("stdout", `String stdout);
      ("stderr", `String stderr); ("sandbox", `Bool sandbox); ("network_mode", match network_mode with Some m -> `String m | None -> `Null);
    ]
and sandbox_or b = b

let ok_exit exit = if exit = 0 then 0 else 1
let exec_audit ~cmd ~sandbox ~network_mode = Session_audit_events.exec ~cmd ~sandbox ~network_mode
let normalize_network_mode = function Some "" -> None | x -> x
