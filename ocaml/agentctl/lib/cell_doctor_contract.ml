(** Pure cell doctor check contracts. *)

let check ~name ~ok ~detail ~required = `Assoc [ ("name", `String name); ("ok", `Bool ok); ("detail", `String detail); ("required", `Bool required) ]
let required_ok checks = List.for_all (fun c -> not (Json_util.bool_default "required" c true) || Json_util.bool_default "ok" c false) checks
let response ~checks = `Assoc [ ("ok", `Bool (required_ok checks)); ("checks", `List checks) ]
let exit_code ~ok = if ok then 0 else 1
let required_names = [ "prosody"; "prosodyctl"; "msgboard"; "bwrap"; "seccomp"; "shared-vhost-quota-module"; "llmproxy" ]
let optional_names = [ "nft" ]
let default_detail ~name ~found = if found then name else "not found on PATH"
let binary_detail ~path = match path with Some p -> p | None -> "not found on PATH"
let prosody_detail ~path = match path with Some p -> p | None -> "not found on PATH (apt install prosody)"
let prosodyctl_detail ~path = match path with Some p -> p | None -> "not found on PATH (apt install prosody)"
let bwrap_detail ~path = match path with Some p -> p | None -> "not found on PATH (apt install bubblewrap)"
let nft_detail ~path = match path with Some p -> p | None -> "not found on PATH (apt install nftables)"
let msgboard_detail ~path = match path with Some p -> p | None -> "msgboard source not found (set MSGBOARD_SOURCE)"
let seccomp_detail ~ok = if ok then "BPF seccomp supported" else "not supported (tier-1 isolation degrades)"
let llmproxy_detail ~path = match path with Some p -> p | None -> "llmproxy binary not found (nix build .#llmproxy)"
let shared_vhost_module_detail ~path = match path with Some p -> p | None -> "mod_cell_quota.lua not found"
let shared_vhost_module_present_detail ~path = path
let msgboard_found_detail ~path = path
let gateway_checks_required = false
let ok_result ~checks = required_ok checks
let checks_list_response ~checks = response ~checks

let gateway_config_detail ~url ~url_ok ~state_ok ~state_raw ~source =
  let base = url ^ " (" ^ source ^ ")" in
  let base = if url_ok then base else base ^ "; invalid url (want http://host:port)" in
  if state_ok then base
  else if state_raw <> "" then base ^ "; state dir missing"
  else base ^ "; state dir not set"

let gateway_config_check ~url ~url_ok ~state_ok ~state_raw ~source =
  check ~name:"llmproxy-gateway-config" ~ok:(url_ok && state_ok)
    ~detail:(gateway_config_detail ~url ~url_ok ~state_ok ~state_raw ~source) ~required:false

let gateway_health_detail ~url ~code = Printf.sprintf "%s/health HTTP %d" url code
let gateway_unreachable_detail ~url ~error =
  Printf.sprintf "%s/health unreachable: %s" url (String.sub error 0 (min 120 (String.length error)))

let gateway_health_check ~url ~code =
  check ~name:"llmproxy-gateway-health" ~ok:(code >= 200 && code < 300)
    ~detail:(gateway_health_detail ~url ~code) ~required:false

let gateway_unreachable_check ~url ~error =
  check ~name:"llmproxy-gateway-health" ~ok:false
    ~detail:(gateway_unreachable_detail ~url ~error) ~required:false

let gateway_not_configured_check name detail =
  check ~name ~ok:true ~detail ~required:false
let gateway_health_not_configured_check = gateway_not_configured_check "llmproxy-gateway-health"
let gateway_bind_not_configured_check = gateway_not_configured_check "gateway-bind"
let gateway_bind_detail ~host ~port ~reachable =
  let base = Printf.sprintf "%s:%d" host port in
  if reachable then base ^ " listening"
  else if String.length host >= 7 && String.sub host 0 7 = "10.200." then
    base ^ " not listening; bridge address " ^ host
    ^ " requires agentctl-cells0 (sudo scripts/provision-cell.sh --apply --cell <id>)"
  else base ^ " not listening"

let gateway_bind_check ~host ~port ~reachable =
  check ~name:"gateway-bind" ~ok:reachable
    ~detail:(gateway_bind_detail ~host ~port ~reachable) ~required:false

let cells_bridge_missing_detail = "agentctl-cells0 missing (run scripts/provision-cell.sh --apply --cell <id> as root)"
let cells_bridge_ip_missing_detail = "ip(8) not found; agentctl-cells0 not present"
let cells_bridge_present_detail = "agentctl-cells0 present"
let cells_bridge_failed_detail ~error =
  let err = String.sub error 0 (min 120 (String.length error)) in
  "agentctl-cells0 check failed: " ^ err

let cells_bridge_failed_check ~error =
  check ~name:"cells-bridge" ~ok:false ~detail:(cells_bridge_failed_detail ~error) ~required:false

let cells_bridge_check ~ip_found ~present =
  if not ip_found then
    check ~name:"cells-bridge" ~ok:false
      ~detail:cells_bridge_ip_missing_detail ~required:false
  else if present then
    check ~name:"cells-bridge" ~ok:true ~detail:cells_bridge_present_detail ~required:false
  else
    check ~name:"cells-bridge" ~ok:false
      ~detail:cells_bridge_missing_detail
      ~required:false

let provisioning_none_detail = "no tier-2 cells"
let provisioning_ok_detail ~tier2 = "tier-2 cells provisioned: " ^ String.concat ", " tier2
let provisioning_failed_detail ~failing =
  Printf.sprintf "not provisioned: %s (sudo scripts/provision-cell.sh --apply --cell <id>)" (String.concat ", " failing)

let provisioning_check ~tier2 ~failing =
  if tier2 = [] then
    check ~name:"provisioning" ~ok:true ~detail:provisioning_none_detail ~required:false
  else if failing = [] then
    check ~name:"provisioning" ~ok:true ~detail:(provisioning_ok_detail ~tier2) ~required:false
  else
    check ~name:"provisioning" ~ok:false
      ~detail:(provisioning_failed_detail ~failing) ~required:false

let gateway_health_path = "/health"
let gateway_config_name = "llmproxy-gateway-config"
let gateway_health_name = "llmproxy-gateway-health"
let gateway_bind_name = "gateway-bind"
let cells_bridge_name = "cells-bridge"
let provisioning_name = "provisioning"
let gateway_not_configured_detail = "not configured"
let gateway_health_not_configured_default_check = gateway_not_configured_check "llmproxy-gateway-health" gateway_not_configured_detail
let gateway_bind_not_configured_default_check = gateway_not_configured_check "gateway-bind" gateway_not_configured_detail
let gateway_config_not_configured_detail = "not configured (per-cell quota proxy mode)"
let gateway_config_not_configured_check =
  gateway_not_configured_check "llmproxy-gateway-config" gateway_config_not_configured_detail
let bridge_prefix = "10.200."
