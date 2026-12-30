(** Pure shared-vhost command response contracts. *)

let status_response ~config ~cells ~count ~accounting ~budgets =
  `Assoc [ ("config", `String config); ("cells", `List (List.map (fun s -> `String s) cells)); ("count", `Int count); ("accounting", `List accounting); ("budgets", `List budgets) ]
let already_running_response = `Assoc [ ("ok", `Bool true); ("already_running", `Bool true) ]
let start_response ~pid ~config = `Assoc [ ("ok", `Bool true); ("pid", `Int pid); ("config", `String config) ]
let check_response ~ok ~prosody ~config ~shared_dir ~cells ~missing = `Assoc [ ("ok", `Bool ok); ("prosody", match prosody with Some p -> `String p | None -> `Null); ("config", `String config); ("shared_dir", `String shared_dir); ("cells", `List (List.map (fun s -> `String s) cells)); ("missing", `List (List.map (fun s -> `String s) missing)) ]
let stop_response = `Assoc [ ("ok", `Bool true); ("stopped", `Bool true) ]
let check_exit ~ok = if ok then 0 else 1
let valid_sub = function "status" | "render" | "check" | "start" | "stop" -> true | _ -> false
let sub_error = "agentctl cell comms shared-vhost: status|render|check|start|stop"
let status_sub_default = "status"
let pid_file ~shared_dir = Filename.concat shared_dir "prosody.pid"
let data_dir ~shared_dir = Filename.concat shared_dir "data"
let write_test_path ~shared_dir = Filename.concat (data_dir ~shared_dir) ".write-test"
