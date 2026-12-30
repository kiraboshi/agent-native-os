(** Pure session exec, CUA, and task response contracts. *)

let parse_cua_args args_json =
  match Yojson.Safe.from_string args_json with
  | `Assoc _ as j -> Ok j
  | _ -> Error "agentctl: --args-json must be a JSON object"
  | exception Yojson.Json_error e -> Error (Printf.sprintf "agentctl: invalid --args-json: %s" e)

let cua_exit ~exit_code ~refusal = if exit_code = 0 && not refusal then 0 else 1

let exec_requires_running ~session_id ~status =
  if status = "running" then Ok () else Error (Printf.sprintf "agentctl: session %s is %s, not running" session_id status)

let exec_requires_command cmd =
  match cmd with [] -> Error "agentctl: exec requires a command after --" | _ -> Ok cmd

let exec_timeout ~timeout ~stderr = Printf.sprintf "%stimeout after %ss" stderr timeout

let exec_response ~session_id ~exit_code ~stdout ~stderr ~sandbox ~network_mode =
  `Assoc
    [
      ("ok", `Bool (exit_code = 0));
      ("session", `String session_id);
      ("exit", `Int exit_code);
      ("stdout", `String stdout);
      ("stderr", `String stderr);
      ("sandbox", `Bool sandbox);
      ("network_mode", match network_mode with Some m -> `String m | None -> `Null);
    ]

let exec_exit = function 0 -> 0 | _ -> 1

let task_running_status = function "running" | "starting" -> true | _ -> false
let task_should_exit status = not (task_running_status status)
