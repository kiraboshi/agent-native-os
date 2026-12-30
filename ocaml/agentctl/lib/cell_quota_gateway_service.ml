(** P2 shared llmproxy gateway config resolution. *)

let config_path () =
  match Sys.getenv_opt "AGENTCTL_LLMPROXY_CONFIG" with
  | Some p when String.trim p <> "" -> Some p
  | _ -> Option.map (fun h -> Filename.concat h ".config/agent-native-os/llmproxy-gateway.json") (Sys.getenv_opt "HOME")

let config_json () =
  match config_path () with
  | None -> `Assoc []
  | Some p -> (match State_store.read_json p with Ok j -> j | Error _ -> `Assoc [])

let gateway_url () =
  let env = match Sys.getenv_opt "AGENTCTL_LLMPROXY_GATEWAY" with Some v -> String.trim v | None -> "" in
  let v = if env <> "" then env else Json_util.string_default "url" (config_json ()) "" in
  let v = String.trim v in
  let n = String.length v in
  if n > 0 && v.[n - 1] = '/' then String.sub v 0 (n - 1) else v

let gateway_state () =
  let env = match Sys.getenv_opt "AGENTCTL_LLMPROXY_STATE" with Some v -> String.trim v | None -> "" in
  let v = if env <> "" then env else Json_util.string_default "state" (config_json ()) "" in
  if v <> "" && Sys.file_exists v && Sys.is_directory v then Some v else None
