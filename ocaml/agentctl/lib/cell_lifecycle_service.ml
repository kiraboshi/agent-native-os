(** P2 real cell start/stop orchestration using Host_executor. *)

let run_dir ~root cell_id = Filename.concat (State_store.cell_dir root cell_id) "run"
let pidfile ~root cell_id name = Filename.concat (run_dir ~root cell_id) (name ^ ".pid")
let logfile ~root cell_id name = Filename.concat (run_dir ~root cell_id) (name ^ ".log")

let path_env () =
  match Sys.getenv_opt "PATH" with Some p when p <> "" -> p | _ -> "/usr/bin:/bin"

let checkout_root () =
  match Sys.getenv_opt "AGENTCTL_CHECKOUT" with
  | Some p when p <> "" -> p
  | _ -> Sys.getcwd ()


let port_of_cell cell name default =
  match Json_util.member "ports" cell with
  | Some (`Assoc f) -> (match List.assoc_opt name f with Some (`Int i) -> i | _ -> default)
  | _ -> default

let port_open ~port = Net_probe.tcp_open ~host:"127.0.0.1" ~port ~timeout:0.5

let env_array env =
  Array.of_list (List.map (fun (k, v) -> k ^ "=" ^ v) env)

let spawn_with_env ~argv ~env ~log_path ~pidfile =
  let devnull = Unix.openfile "/dev/null" [ Unix.O_RDONLY ] 0 in
  let fd = Unix.openfile log_path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_APPEND ] 0o600 in
  (try Unix.close devnull with Unix.Unix_error _ -> ());
  (try Unix.close fd with Unix.Unix_error _ -> ());
  Host_executor.spawn_detached_env ~argv ~env ~log_path ~pidfile

let find_binary name =
  let path = path_env () in
  let parts = String.split_on_char ':' path in
  let rec loop = function
    | [] -> None
    | dir :: rest ->
        let p = Filename.concat dir name in
        if Sys.file_exists p then Some p else loop rest
  in
  loop parts

let bwrap_available () = find_binary "bwrap" <> None

let isolation_active ~cell =
  let policy =
      match Json_util.member "network" cell with
      | Some n -> Json_util.string_default "policy" n "loopback-only"
      | None -> "loopback-only"
    in
    policy <> "none" && bwrap_available ()

let isolated_argv ~cell_id ~cell argv =
  if not (isolation_active ~cell) then argv else Cell_isolation_service.wrap ~cell_id ~cell argv

let comms_ports ~cell =
  if isolation_active ~cell then (5222, 8080)
  else (port_of_cell cell "xmpp_c2s" 5222, port_of_cell cell "msgboard" 8080)

let read_credential key =
  let home = Option.value ~default:"/root" (Sys.getenv_opt "HOME") in
  let cred = Filename.concat (Filename.concat home ".dsh") ".credentials.yaml" in
  let from_file =
    match State_store.read_file cred with
    | None -> None
    | Some text ->
        String.split_on_char '\n' text
        |> List.find_map (fun line ->
               let t = String.trim line in
               match String.index_opt t ':' with
               | None -> None
               | Some i ->
                   let k = String.trim (String.sub t 0 i) in
                   if k = key then
                     let v = String.trim (String.sub t (i + 1) (String.length t - i - 1)) in
                     if v <> "" then Some v else None
                   else None)
  in
  match from_file with Some v -> Some v | None -> Sys.getenv_opt key

let base_env ~root ~cell_id ~cell =
  let cdir = State_store.cell_dir root cell_id in
  let iso = isolation_active ~cell in
  let c2s = if iso then 5222 else port_of_cell cell "xmpp_c2s" 5222 in
  let mport = if iso then 8080 else port_of_cell cell "msgboard" 8080 in
  let dsh_web = if iso then 30 + 3080 else port_of_cell cell "dsh_web" 3080 in
  let domain = match Json_util.member "xmpp" cell with Some x -> Json_util.string_default "domain" x "" | None -> "" in
  let muc = match Json_util.member "xmpp" cell with Some x -> Json_util.string_default "muc_domain" x "" | None -> "" in
  let profile = match Json_util.member "dsh" cell with Some d -> Json_util.string_default "profile" d "cell" | None -> "cell" in
  let runtime_bin = match Sys.getenv_opt "HOME" with Some h -> let p = Filename.concat h ".local/share/deepseek-harness/runtime/bin" in if Sys.file_exists p then Some p else None | None -> None in
  let path = match runtime_bin with Some b -> b ^ ":" ^ path_env () | None -> path_env () in
  [
    ("PATH", path);
    ("HOME", Filename.concat cdir "workspace");
    ("DSH_HOME", Filename.concat cdir "dsh-home");
    ("DSH_PROFILE", profile);
    ("AGENT_XMPP_HOST", "127.0.0.1");
    ("AGENT_XMPP_PORT", string_of_int c2s);
    ("AGENT_XMPP_DOMAIN", domain);
    ("AGENT_XMPP_MUC_DOMAIN", muc);
    ("AGENT_XMPP_CONFIG_DIR", Filename.concat cdir "agent-xmpp");
    ("AGENT_XMPP_NAME", "cell-lead");
    ("CELL_ID", cell_id);
    ("CELL_MSGBOARD_URL", "http://127.0.0.1:" ^ string_of_int mport);
    ("CELL_DSH_WEB_URL", "http://127.0.0.1:" ^ string_of_int dsh_web);
  ] @ (
    let tok_file = Filename.concat (Filename.concat (Filename.concat cdir "comms") "msgboard") "agent-tokens.json" in
    let acct_file = Filename.concat (Filename.concat cdir "agent-xmpp") "accounts.json" in
    let qk = Filename.concat (Filename.concat cdir "dsh-home") "quota-key.txt" in
    let tok = match State_store.read_json tok_file with Ok j -> (match Json_util.member "cell-lead" j with Some x -> Json_util.string_opt "token" x | None -> None) | Error _ -> None in
    let pw = match State_store.read_json acct_file with Ok j -> (match Json_util.member "cell-lead" j with Some x -> Json_util.string_opt "password" x | None -> None) | Error _ -> None in
    let q = match State_store.read_file qk with Some v when String.trim v <> "" -> Some (String.trim v) | _ -> None in
    (match tok with Some t -> [ ("CELL_MSGBOARD_TOKEN", t) ] | None -> []) @
    (match pw with Some p -> [ ("AGENT_XMPP_PASSWORD", p) ] | None -> []) @
    (match q with Some k -> [ ("CELL_QUOTA_KEY", k) ] | None -> []) @
    (match q with Some _ -> [] | None -> match read_credential "TRYMORSE_API_KEY" with Some k when k <> "" -> [ ("TRYMORSE_API_KEY", k) ] | _ -> []))


let dsh_binary () =
  match Sys.getenv_opt "AGENTCTL_DSH_BIN" with
  | Some p when p <> "" -> p
  | _ -> (
      match find_binary "dsh" with
      | Some p -> p
      | None -> (
          match Sys.getenv_opt "HOME" with
          | Some h ->
              let p = Filename.concat h ".local/share/deepseek-harness/runtime/bin/dsh" in
              if Sys.file_exists p then p else failwith "agentctl cell: dsh not found on PATH"
          | None -> failwith "agentctl cell: dsh not found on PATH"))

let ensure_run_dir ~root cell_id =
  State_store.rec_mkdir (run_dir ~root cell_id)

let start_comms ~root ~cell_id ~cell =
  ensure_run_dir ~root cell_id;
  let c2s, mport = comms_ports ~cell in
  let prosody = match find_binary "prosody" with Some p -> p | None -> failwith "agentctl cell: prosody not found on PATH" in
  let cfg_dir = Filename.concat (Filename.concat (State_store.cell_dir root cell_id) "comms") "prosody" in
  State_store.rec_mkdir cfg_dir;
  let cfg = Filename.concat cfg_dir "prosody.cfg.lua" in
  if not (Sys.file_exists cfg) then (
    let oc = open_out_gen [ Open_creat; Open_trunc; Open_wronly; Open_binary ] 0o600 cfg in
    output_string oc ("-- generated by ocaml agentctl\nVirtualHost \"" ^ Json_util.string_default "domain" (match Json_util.member "xmpp" cell with Some x -> x | None -> `Assoc []) "" ^ "\"\n");
    close_out oc);
  let env = base_env ~root ~cell_id ~cell in
  let pid =
    spawn_with_env
      ~argv:(isolated_argv ~cell_id ~cell [ prosody; "--config"; cfg; "-F" ])
      ~env ~log_path:(logfile ~root cell_id "prosody")
      ~pidfile:(pidfile ~root cell_id "prosody")
  in
  let ok =
    if isolation_active ~cell then
      let deadline = Unix.gettimeofday () +. 20.0 in
      let rec loop () =
        if Cell_probe_service.port_open ~root ~cell_id ~port:c2s ~host:"127.0.0.1" ~timeout:0.5 then true
        else if Unix.gettimeofday () >= deadline then false
        else (Unix.sleepf 0.25; loop ())
      in
      loop ()
    else Host_executor.wait_port ~port:c2s ~secs:20.0 ()
  in
  ignore mport;
  (pid, ok)

let start_dsh ~root ~cell_id ~cell =
  let port = if isolation_active ~cell then 30 + 3080 else port_of_cell cell "dsh_web" 3080 in
  let profile = match Json_util.member "dsh" cell with Some d -> Json_util.string_default "profile" d "cell" | None -> "cell" in
  let env = base_env ~root ~cell_id ~cell in
  let cmd = [ dsh_binary (); "--profile"; profile; "--port"; string_of_int port; "--no-open" ] in
  let pid =
    if isolation_active ~cell && Supervisor_service.supervisor_alive ~root cell_id then (
      let ok = Supervisor_service.add ~root ~cell_id ~name:"dsh" ~cmd ~env:(Some env) in
      if not ok then failwith "supervisor refused dsh service";
      let pidfile = pidfile ~root cell_id "dsh" in
      match State_store.read_file pidfile with Some s -> (try int_of_string (String.trim s) with _ -> 0) | None -> 0)
    else
      spawn_with_env
        ~argv:(isolated_argv ~cell_id ~cell cmd)
        ~env ~log_path:(logfile ~root cell_id "dsh")
        ~pidfile:(pidfile ~root cell_id "dsh")
  in
  let ok =
    if isolation_active ~cell then
      let deadline = Unix.gettimeofday () +. 30.0 in
      let rec loop () =
        if Cell_probe_service.port_open ~root ~cell_id ~port ~host:"127.0.0.1" ~timeout:0.5 then true
        else if Unix.gettimeofday () >= deadline then false
        else (Unix.sleepf 0.25; loop ())
      in
      loop ()
    else Host_executor.wait_port ~port ~secs:30.0 ()
  in
  (pid, ok)

let stop_pidfile ~root cell_id name =
  Host_executor.stop_pidfile (pidfile ~root cell_id name)

let start ~root ~cell_id =
  match State_store.read_cell root cell_id with
  | Error e -> Json_util.error "no_such_cell" e
  | Ok cell ->
      if Json_util.string_default "status" cell "" = "QUARANTINED" then Cell_lifecycle_commands.quarantined
      else match Cell_start_access_service.precheck ~cell_id ~cell with
      | Some err -> err
      | None ->
        try
          let cell =
            let gw = Cell_quota_gateway_service.gateway_url () in
            if gw <> "" then (
              let updated, changed = Cell_quota_egress_service.ensure ~cell ~url:gw in
              if changed then State_store.write_cell root cell_id updated;
              updated)
            else cell
          in
          let setup = Cell_quota_setup_service.setup ~root ~cell_id ~cell in
          let key_id = Json_util.string_opt "key_id" setup in
          ignore (Cell_quota_service.rewrite_profile ~root ~cell_id ~cell);
          let comms = Comms_service.start ~root ~cell_id ~cell in
          print_endline (Yojson.Safe.pretty_to_string comms);
          if not (Json_util.bool_default "ok" comms false) then comms
          else
            let quota = Quota_proxy_service.start ~root ~cell_id ~cell in
            let qs = Json_util.bool_default "started" quota false in
            let qport = Quota_proxy_service.quota_port ~cell in
            let updated_with_quota =
              match cell with
              | `Assoc f ->
                  let q = match Json_util.member "quota" cell with Some v -> v | None -> `Assoc [] in
                  let q =
                    match q with
                    | `Assoc qf -> `Assoc (("proxy", Cell_lifecycle_commands.quota_proxy_record ~started:qs ~port:qport ~key_id) :: List.remove_assoc "proxy" qf)
                    | _ -> q
                  in
                  `Assoc (("quota", q) :: List.remove_assoc "quota" f)
              | _ -> cell
            in
            State_store.write_cell root cell_id updated_with_quota;
            ignore (Audit_store.append_cell root cell_id ~action:"cell.quota.proxy" ~detail:(`Assoc [ ("port", `Int qport); ("started", `Bool qs) ]));
            let dsh_pid, dsh_ok = start_dsh ~root ~cell_id ~cell in
            let dsh_port = if Cell_isolation_service.active ~cell then 30 + 3080 else port_of_cell cell "dsh_web" 3080 in
            if not dsh_ok then
              Dsh_start_contract.boot_failed ~pid:(if dsh_pid > 0 then Some dsh_pid else None) ~port:dsh_port ~timeout:30
            else (
              print_endline (Yojson.Safe.pretty_to_string (`Assoc [ ("ok", `Bool true); ("pid", `Int dsh_pid); ("port", `Int dsh_port) ]));
              let updated = Cell_lifecycle_commands.active_update ~cell ~last_activity:(Json_util.now_iso ()) in
              State_store.write_cell root cell_id updated;
              ignore (Audit_store.append_cell root cell_id ~action:"cell.start" ~detail:(`Assoc []));
              Cell_lifecycle_commands.start_response ~cell_id)
        with Failure e -> Json_util.error "cell_error" e

let stop ~root ~cell_id =
  match State_store.read_cell root cell_id with
  | Error e -> Json_util.error "no_such_cell" e
  | Ok cell ->
      ignore (stop_pidfile ~root cell_id "dsh");
      ignore (Msgboard_service.stop ~root ~cell_id);
      ignore (Comms_service.stop ~root ~cell_id ~cell);
      ignore (Supervisor_service.stop_supervisor ~root ~cell_id);
      ignore (Quota_proxy_service.stop ~root ~cell_id);
      let updated = Cell_lifecycle_commands.stopped_update ~cell in
      State_store.write_cell root cell_id updated;
      ignore (Audit_store.append_cell root cell_id ~action:"cell.stop" ~detail:(`Assoc []));
      Cell_lifecycle_commands.stop_response ~cell_id
