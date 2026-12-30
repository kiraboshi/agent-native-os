(** Pure session exec, CUA, and task response contracts. *)

let parse_cua_args args_json =
  match Yojson.Safe.from_string args_json with
  | `Assoc _ as j -> Ok j
  | _ -> Error "agentctl: --args-json must be a JSON object"
  | exception Yojson.Json_error e -> Error (Printf.sprintf "agentctl: invalid --args-json: %s" e)

let cua_exit ~exit_code ~refusal = if exit_code = 0 && not refusal then 0 else 1

let browser_tools = [ "browser_prepare"; "get_browser_state"; "browser_cdp" ]

let desktop_tools =
  [ "list_windows"; "get_desktop_state"; "get_window_state"; "click";
    "type_text"; "press_key"; "run_steps" ]

let allowed_tools = browser_tools @ desktop_tools

let is_allowed_tool tool = List.mem tool allowed_tools

let tool_not_allowlisted ~tool =
  `Assoc
    [
      ("refusal",
        `Assoc
          [
            ("code", `String "tool_not_allowlisted");
            ("message", `String (Printf.sprintf "tool '%s' is not in the controller allowlist" tool));
          ]);
      ("status", `String "refused");
      ("refused", `Bool true);
      ("_exit", `Int 1);
    ]

let cua_socket ~cua_mode ~tool ~socket ~cua_socket ~cua_browser_socket =
  match socket with
  | Some s when s <> "" -> s
  | _ ->
      if cua_mode = "bounded" && List.mem tool browser_tools then cua_browser_socket
      else cua_socket

let cua_command ~driver ~tool ~args_json ~socket ~screenshot_out =
  let args =
    [ driver; "call"; tool; args_json ]
    @ (match screenshot_out with Some p -> [ "--screenshot-out-file"; p ] | None -> [])
    @ [ "--socket"; socket ]
  in
  args

let cua_refusal_from_stderr ~exit_code ~refusal ~stderr =
  let has_sub s sub =
    let n = String.length s and m = String.length sub in
    let rec loop i =
      if i + m > n then false
      else if String.sub s i m = sub then true
      else loop (i + 1)
    in
    loop 0
  in
  if exit_code <> 0 && not refusal
     && (has_sub stderr "Permission denied"
         || has_sub stderr "outside the capability manifest")
  then
    `Assoc
      [
        ("refusal", `Assoc [ ("message", `String (String.trim stderr)) ]);
        ("refused", `Bool true);
      ]
  else `Assoc []

let cua_response ~exit_code ~stdout_json =
  let parsed =
    match stdout_json with
    | Some text when String.trim text <> "" -> (
        match Yojson.Safe.from_string text with
        | `Assoc _ as j -> j
        | j -> `Assoc [ ("result", j) ]
        | exception Yojson.Json_error _ -> `Assoc [ ("raw_stdout", `String (String.trim text)) ])
    | _ -> `Assoc []
  in
  let parsed =
    match parsed with
    | `Assoc f ->
        `Assoc (("_exit", `Int exit_code) :: List.remove_assoc "_exit" f)
    | _ -> parsed
  in
  parsed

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
