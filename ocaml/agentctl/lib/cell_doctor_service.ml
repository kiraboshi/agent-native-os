(** P2 real cell doctor checks. *)

let checkout_root () = Option.value ~default:(Sys.getcwd ()) (Sys.getenv_opt "AGENTCTL_CHECKOUT")

let find_binary name =
  let path = Option.value ~default:"/usr/bin:/bin" (Sys.getenv_opt "PATH") in
  String.split_on_char ':' path |> List.find_map (fun d -> let p = Filename.concat d name in if Sys.file_exists p && not (Sys.is_directory p) then Some p else None)

let msgboard_source () =
  let home = Option.value ~default:"/root" (Sys.getenv_opt "HOME") in
  let src = Msgboard_paths.source_src home in
  let venv = Msgboard_paths.source_venv home in
  if not (Sys.file_exists src && Sys.is_directory src) then None
  else
    let has_site =
      if Sys.file_exists venv && Sys.is_directory venv then
        Sys.readdir venv |> Array.to_list
        |> List.exists (fun name ->
               String.starts_with ~prefix:"python" name
               && Sys.file_exists (Filename.concat (Filename.concat venv name) "site-packages"))
      else false
    in
    if has_site then Some src else None

let source_exists () = msgboard_source () <> None

let resolve_llmproxy () =
  let absolute p =
    if Filename.is_relative p then Filename.concat (Sys.getcwd ()) p else p
  in
  let executable p = Sys.file_exists p && not (Sys.is_directory p) in
  let stage = "/var/lib/agentctl-service/llmproxy/bin/llmproxy" in
  let checkout = checkout_root () in
  let wrapper = Filename.concat checkout "bin/llmproxy" in
  let cands = [ stage; wrapper ] in
  let found = List.find_opt executable cands in
  let path_found =
    match found with
    | Some p -> Some p
    | None -> (
        let path = Option.value ~default:"/usr/bin:/bin" (Sys.getenv_opt "PATH") in
        String.split_on_char ':' path
        |> List.find_map (fun d -> let p = Filename.concat d "llmproxy" in if executable p then Some p else None))
  in
  match path_found with
  | None -> Some (absolute wrapper)
  | Some p when p = wrapper ->
      let root = Filename.dirname (Filename.dirname p) in
      let built =
        [ Filename.concat root "result-llmproxy/bin/llmproxy";
          Filename.concat root "ocaml/llmproxy/_build/default/bin/main.exe" ]
        |> List.find_opt executable
      in
      Some (match built with Some b -> absolute b | None -> absolute p)
  | Some p -> Some (absolute p)

let root_dir () =
  match Sys.getenv_opt "AGENTCTL_ROOT" with
  | Some v when String.trim v <> "" -> String.trim v
  | _ -> Sys.getcwd ()

let url_valid url =
  match Uri.scheme (Uri.of_string url) with
  | Some ("http" | "https") -> Uri.host (Uri.of_string url) <> None
  | _ -> false

let gateway_checks ~root () =
  let url = Cell_quota_gateway_service.gateway_url () in
  if url = "" then
    [
      Cell_doctor_contract.gateway_config_not_configured_check;
      Cell_doctor_contract.gateway_health_not_configured_default_check;
      Cell_doctor_contract.gateway_bind_not_configured_default_check;
    ]
  else
    let env_url = match Sys.getenv_opt "AGENTCTL_LLMPROXY_URL" with Some v -> String.trim v <> "" | None -> false in
    let env_state = match Sys.getenv_opt "AGENTCTL_LLMPROXY_STATE" with Some v -> String.trim v | None -> "" in
    let cfg = Cell_quota_gateway_service.config_json () in
    let url_ok = url_valid url in
    let state_raw = if env_state <> "" then env_state else Json_util.string_default "state" cfg "" in
    let state_raw = String.trim state_raw in
    let state_ok = state_raw <> "" && Sys.file_exists state_raw && Sys.is_directory state_raw in
    let src = if env_url then "env" else "config file" in
    let config_check = Cell_doctor_contract.gateway_config_check ~url ~url_ok ~state_ok ~state_raw ~source:src in
    let health_check =
      let u = Uri.of_string url in
      let host = Option.value ~default:"127.0.0.1" (Uri.host u) in
      let port = Option.value ~default:(if Uri.scheme u = Some "https" then 443 else 80) (Uri.port u) in
      try
        let r = Http_client.request ~host ~port ~method_:"GET" ~path:"/health" ~headers:[] ~body:None ~timeout:2.0 in
        if r.Dsh_api.status >= 200 && r.Dsh_api.status < 300 then Cell_doctor_contract.gateway_health_check ~url ~code:r.Dsh_api.status
        else Cell_doctor_contract.gateway_health_check ~url ~code:r.Dsh_api.status
      with
      | Unix.Unix_error (Unix.ETIMEDOUT, _, _) | Unix.Unix_error (Unix.EWOULDBLOCK, _, _) ->
          Cell_doctor_contract.gateway_unreachable_check ~url ~error:"<urlopen error timed out>"
      | Unix.Unix_error (Unix.ECONNREFUSED, _, _) ->
          Cell_doctor_contract.gateway_unreachable_check ~url ~error:"<urlopen error [Errno 111] Connection refused>"
      | e -> Cell_doctor_contract.gateway_unreachable_check ~url ~error:(Printexc.to_string e)
    in
    let host, port = Quota_gateway_contract.gateway_host_port ~url in
    let reachable = Net_probe.tcp_open ~host ~port ~timeout:2.0 in
    let bind_check = Cell_doctor_contract.gateway_bind_check ~host ~port ~reachable in
    let bridge_check =
      match find_binary "ip" with
      | None -> Cell_doctor_contract.cells_bridge_check ~ip_found:false ~present:false
      | Some ip_bin ->
          let argv = [ ip_bin; "link"; "show"; "agentctl-cells0" ] in
          (try
             let rc, _, _ = Cell_provision_service.run_command (Array.of_list argv) in
             Cell_doctor_contract.cells_bridge_check ~ip_found:true ~present:(rc = 0)
           with e -> Cell_doctor_contract.cells_bridge_failed_check ~error:(Printexc.to_string e))
    in
    let provisioning_check =
      let cells_dir = Filename.concat root "cells" in
      let tier2 =
        if Sys.file_exists cells_dir && Sys.is_directory cells_dir then
          Sys.readdir cells_dir |> Array.to_list |> List.sort String.compare
          |> List.filter_map (fun name ->
                 let p = Filename.concat (Filename.concat cells_dir name) "cell.json" in
                 match State_store.read_json p with
                 | Ok c when Json_util.string_default "tier" c "" = "service-account" ->
                     Some (Json_util.string_default "id" c name)
                 | _ -> None)
        else []
      in
      if tier2 = [] then Cell_doctor_contract.provisioning_check ~tier2:[] ~failing:[]
      else
        let script = Filename.concat (checkout_root ()) "scripts/provision-cell.sh" in
        let failing =
          List.filter
            (fun cid ->
              try
                let rc, _, _ =
                  Cell_provision_service.run_command (Array.of_list [ script; "--check"; "--cell"; cid ])
                in
                rc <> 0
              with _ -> true)
            tier2
        in
        Cell_doctor_contract.provisioning_check ~tier2 ~failing
    in
    [ config_check; health_check; bind_check; bridge_check; provisioning_check ]

let run ?(root = root_dir ()) () =
  let add name ok detail required = Cell_doctor_contract.check ~name ~ok ~detail ~required in
  let checks = ref [] in
  let p = find_binary "prosody" in
  checks := add "prosody" (p <> None) (Cell_doctor_contract.prosody_detail ~path:p) true :: !checks;
  let pc = find_binary "prosodyctl" in
  checks := add "prosodyctl" (pc <> None) (Cell_doctor_contract.prosodyctl_detail ~path:pc) true :: !checks;
  let msgboard_path = msgboard_source () in
  checks := add "msgboard" (msgboard_path <> None) (Cell_doctor_contract.msgboard_detail ~path:msgboard_path) true :: !checks;
  let bw = find_binary "bwrap" in
  checks := add "bwrap" (bw <> None) (Cell_doctor_contract.bwrap_detail ~path:bw) true :: !checks;
  let nft = find_binary "nft" in
  checks := add "nft" (nft <> None) (Cell_doctor_contract.nft_detail ~path:nft) false :: !checks;
  checks := add "seccomp" true (Cell_doctor_contract.seccomp_detail ~ok:true) true :: !checks;
  let modp = Filename.concat (Filename.concat (checkout_root ()) "spec/prosody-modules") "mod_cell_quota.lua" in
  checks := add "shared-vhost-quota-module" (Sys.file_exists modp) (Cell_doctor_contract.shared_vhost_module_detail ~path:(if Sys.file_exists modp then Some modp else None)) true :: !checks;
  let lp = resolve_llmproxy () in
  let lp_ok = match lp with Some p -> Sys.file_exists p && not (Sys.is_directory p) | None -> false in
  checks := add "llmproxy" lp_ok (Cell_doctor_contract.llmproxy_detail ~path:(if lp_ok then lp else None)) true :: !checks;
  let checks = List.rev !checks in
  let checks = checks @ gateway_checks ~root () in
  Cell_doctor_contract.response ~checks
