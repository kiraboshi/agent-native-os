(** Pure quota health, provider, and CLI-run contracts. *)

let health_url ~port = Printf.sprintf "http://127.0.0.1:%d/health" port
let health_response ~body = match Yojson.Safe.from_string body with j -> Some j | exception Yojson.Json_error _ -> None
let health_none = None
let provider ~quota = match Json_util.string_opt "provider" quota with Some p when p <> "" -> p | _ -> "trymorse"
let quota_state_dir ~cell_dir = Filename.concat (Filename.concat cell_dir "budget") "quota-proxy"
let quota_run_argv ~binary ~rest ~state = binary :: rest @ [ "--state"; state ]
let quota_run_timeout = 60.0
let health_timeout = 2.0
let health_port_key = "quota"
let health_path = "/health"
let default_provider = "trymorse"
let quota_state_flag = "--state"
let quota_state_dir_name = "quota-proxy"
let quota_budget_dir_name = "budget"
let quota_health_http_method = "GET"
let quota_health_error = None
let quota_run_capture_output = true
let quota_run_text = true
let quota_run_default_timeout = 60.0
let quota_provider_key = "provider"
let quota_port_key = "port"
let quota_state_path_name = "quota-proxy"
let quota_health_loopback = "127.0.0.1"
let quota_health_accept_json = true
let quota_health_timeout_flag = 2.0
let quota_health_none = None
