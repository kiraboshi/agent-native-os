(** Pure shared-vhost daemon status/start/stop contracts. *)

let status_view ~config ~cells ~accounting ~budgets =
  `Assoc
    [
      ("config", `String config);
      ("cells", `List (List.map (fun s -> `String s) cells));
      ("count", `Int (List.length cells));
      ("accounting", `List accounting);
      ("budgets", `List budgets);
    ]

let start_response ~already ~pid ~config =
  if already then `Assoc [ ("ok", `Bool true); ("already_running", `Bool true) ]
  else `Assoc [ ("ok", `Bool true); ("pid", `Int pid); ("config", `String config) ]

let check_response ~missing ~prosody ~config ~shared_dir ~cells =
  `Assoc
    [
      ("ok", `Bool (missing = []));
      ("prosody", match prosody with Some p -> `String p | None -> `Null);
      ("config", `String config);
      ("shared_dir", `String shared_dir);
      ("cells", `List (List.map (fun s -> `String s) cells));
      ("missing", `List (List.map (fun s -> `String s) missing));
    ]

let stop_response = `Assoc [ ("ok", `Bool true); ("stopped", `Bool true) ]

let valid_sub = function "status" | "render" | "check" | "start" | "stop" -> true | _ -> false
let invalid_sub_error = "agentctl cell comms shared-vhost: status|render|check|start|stop"
let start_argv ~prosody ~config = [ prosody; "--config"; config; "-F" ]
