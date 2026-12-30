(** Pure quota proxy state and gateway configuration contracts. *)

let quota_state_dir ~cell_dir = Filename.concat (Filename.concat cell_dir "budget") "quota-proxy"
let provider_key_path ~state = Filename.concat state "provider.key"
let default_provider = "trymorse"
let default_base_url = "https://inference.trymorse.ai/v1"
let default_api_key_env = "TRYMORSE_API_KEY"
let gateway_url_env = "AGENTCTL_LLMPROXY_URL"
let gateway_state_env = "AGENTCTL_LLMPROXY_STATE"
let gateway_config_env = "AGENTCTL_LLMPROXY_CONFIG"
let default_config_path ~home = Filename.concat (Filename.concat (Filename.concat home ".config") "agent-native-os") "llmproxy-gateway.json"
let config_candidates ~home ~config_env = match config_env with Some p when String.trim p <> "" -> [ p ] | _ -> [ default_config_path ~home ]
let gateway_url ~env ~config = let e = match env with Some s -> String.trim s | None -> "" in let c = match Json_util.string_opt "url" config with Some s -> String.trim s | None -> "" in let v = if e <> "" then e else c in if v = "" then None else Some (let rec trim_end s = if String.length s > 0 && s.[String.length s - 1] = '/' then trim_end (String.sub s 0 (String.length s - 1)) else s in trim_end v)
let gateway_state ~env ~config = let e = match env with Some s -> String.trim s | None -> "" in let c = match Json_util.string_opt "state" config with Some s -> String.trim s | None -> "" in let v = if e <> "" then e else c in if v = "" then None else Some v
let provider ~quota = match Json_util.string_opt "provider" quota with Some p when p <> "" -> p | _ -> default_provider
let parse_cli_json stdout = let text = String.trim stdout in match Yojson.Safe.from_string text with j -> Ok j | exception Yojson.Json_error _ -> let rec last_open s i = if i < 0 then None else if s.[i] = '{' then match Yojson.Safe.from_string (String.sub s i (String.length s - i)) with j -> Some j | exception Yojson.Json_error _ -> last_open s (i - 1) else last_open s (i - 1) in match last_open text (String.length text - 1) with Some j -> Ok j | None -> Error "no JSON object in llmproxy output"
let gateway_host_port ~url = let u = Uri.of_string url in let host = match Uri.host u with Some h -> h | None -> "127.0.0.1" in let port = match Uri.port u with Some p -> p | None -> 80 in (host, port)
let egress_entry ~host ~port = Printf.sprintf "%s tcp %d" host port
let ensure_egress_entry ~egress ~host ~port = let e = egress_entry ~host ~port in if List.mem e egress then (false, egress) else (true, egress @ [ e ])
let state_dir_mode = 0o700
let provider_key_mode = 0o600
let quota_run_timeout = 60.0
let default_health_timeout = 2.0
let quota_command_state_flag = "--state"
let provider_add_command = [ "provider"; "add" ]
let provider_key_file_flag = "--api-key-file"
let provider_force_flag = "--force"
let quota_state_dir_name = "quota-proxy"
let quota_budget_dir_name = "budget"
let provider_key_file_name = "provider.key"
let gateway_config_file_name = "llmproxy-gateway.json"
let gateway_url_suffix = "/p/"
let cell_principal_prefix = "cell-"
let gateway_health_path = "/health"
let default_gateway_port = 80
let egress_protocol = "tcp"
let config_default_section = "llmproxy-gateway"
let api_key_placeholder_prefix = "sk-cell-"
