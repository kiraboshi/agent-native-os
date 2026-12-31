(** P2 real quota-proxy process management for cells. *)

let cell_quota ~cell =
  match Json_util.member "quota" cell with Some q -> q | None -> `Assoc []

let quota_port ~cell = Json_util.int_default "port" (cell_quota ~cell) 0
let quota_tokens ~cell = Json_util.int_default "tokens_per_hour" (cell_quota ~cell) 0

let state_dir ~root ~cell_id =
  let d = Filename.concat (Filename.concat (State_store.cell_dir root cell_id) "budget") "quota-proxy" in
  State_store.rec_mkdir d;
  (try Unix.chmod d 0o700 with Unix.Unix_error _ -> ());
  d

let find_binary () =
  let candidates =
    [
      "/var/lib/agentctl-service/llmproxy/bin/llmproxy";
      "bin/llmproxy";
      "result-llmproxy/bin/llmproxy";
      "ocaml/llmproxy/_build/default/bin/main.exe";
    ]
  in
  let executable p = Sys.file_exists p && not (Sys.is_directory p) in
  match List.find_opt executable candidates with
  | Some p -> Some p
  | None -> (
      let path = Option.value ~default:"/usr/bin:/bin" (Sys.getenv_opt "PATH") in
      String.split_on_char ':' path
      |> List.find_map (fun dir ->
             let p = Filename.concat dir "llmproxy" in
             if executable p then Some p else None))

let port_open_netns ~cell ~port =
  let script = Printf.sprintf "python3 -c 'import socket; s=socket.create_connection((\"127.0.0.1\",%d),0.2); s.close()'" port in
  let argv = Session_isolation_service.wrap ~session_dir:(Session_isolation_service.default_session_dir cell) ~data:cell ~cmd:[ "/bin/sh"; "-c"; script ] in
  let rc, _, _ = Cell_provision_service.run_command (Array.of_list argv) in
  rc = 0

let port_open ~port =
  try
    let fd = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
    Unix.setsockopt_float fd Unix.SO_RCVTIMEO 0.2;
    Unix.connect fd (Unix.ADDR_INET (Unix.inet_addr_loopback, port));
    Unix.close fd; true
  with _ -> false

let start ~root ~cell_id ~cell =
  let gw = Cell_quota_gateway_service.gateway_url () in
  if gw <> "" then `Assoc [ ("started", `Bool false); ("skipped", `String "shared-gateway"); ("gateway", `String gw) ]
  else
  let port = quota_port ~cell in
  let isolated = Cell_isolation_service.active ~cell in
  let port_probe () = if isolated then Cell_probe_service.port_open ~root ~cell_id ~port ~host:"127.0.0.1" ~timeout:0.5 else port_open ~port in
  if port <= 0 then Quota_proxy_contract.started_response ~started:false ~port ~in_cell_netns:false
  else if port_probe () then Quota_proxy_contract.already_running ~port
  else
    match find_binary () with
    | None -> Json_util.error "quota_failed" "llmproxy binary not found"
    | Some binary ->
        let state = state_dir ~root ~cell_id in
        if isolated then (
          if not (Supervisor_service.supervisor_alive ~root cell_id) then Quota_proxy_contract.supervisor_missing ~port
          else
            let ok = Supervisor_service.add ~root ~cell_id ~name:"quota" ~cmd:(Quota_proxy_contract.serve_argv ~binary ~port ~state) ~env:None in
            if not ok then Quota_proxy_contract.supervisor_refused ~port
            else
              let deadline = Unix.gettimeofday () +. 15.0 in
              let rec wait () = if port_probe () then true else if Unix.gettimeofday () >= deadline then false else (Unix.sleepf 0.25; wait ()) in
              Quota_proxy_contract.started_response ~started:(wait ()) ~port ~in_cell_netns:true)
        else
        let pidfile = Filename.concat (Filename.concat (State_store.cell_dir root cell_id) "run") "quota.pid" in
        let log = Filename.concat (Filename.concat (State_store.cell_dir root cell_id) "run") "quota.log" in
        let pid = Host_executor.spawn_detached ~argv:(Cell_isolation_service.wrap ~cell_id ~cell (Quota_proxy_contract.serve_argv ~binary ~port ~state)) ~log_path:log ~pidfile in
        let started = Host_executor.wait_port ~port ~secs:15.0 () in
        Quota_proxy_contract.nonisolated_started ~started ~port ~pid

let stop ~root ~cell_id =
  match State_store.read_cell root cell_id with
  | Ok cell when Cell_isolation_service.active ~cell && Supervisor_service.supervisor_alive ~root cell_id ->
      ignore (Supervisor_service.stop ~root ~cell_id ~name:"quota"); true
  | _ ->
      let pidfile = Filename.concat (Filename.concat (State_store.cell_dir root cell_id) "run") "quota.pid" in
      Host_executor.stop_pidfile pidfile

let reset ~root ~cell_id =
  let ledger = Filename.concat (Filename.concat (State_store.cell_dir root cell_id) "budget") "quota.json" in
  let previous = match State_store.read_json ledger with Ok j -> Some j | Error _ -> None in
  State_store.rec_mkdir (Filename.dirname ledger);
  let reset_at = Json_util.now_iso () in
  State_store.atomic_write ledger (Quota_evidence.reset_ledger ~cell_id ~reset_at);
  ignore (Audit_store.append_cell root cell_id ~action:"cell.quota.reset" ~detail:(`Assoc [ ("previous_ledger", `Bool (previous <> None)) ]));
  Quota_evidence.quota_reset_response ~cell_id

let show ~root ~cell_id ~cell =
  let cdir = State_store.cell_dir root cell_id in
  let ledger = Filename.concat (Filename.concat cdir "budget") "quota.json" in
  let data, err =
    if not (Sys.file_exists ledger) then (None, None)
    else match State_store.read_json ledger with Ok j -> (Some j, None) | Error e -> (None, Some e)
  in
  Quota_evidence.quota_state ~cell_id ~cell ~ledger_path:ledger ~ledger_data:data ~ledger_error:err
