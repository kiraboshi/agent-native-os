(** P2 real comms lifecycle: Prosody config/process and controller accounts. *)

let run_command ~argv ~env =
  let env_arr = Array.of_list (List.map (fun (k, v) -> k ^ "=" ^ v) env) in
  let devnull = Unix.openfile "/dev/null" [ Unix.O_RDONLY ] 0 in
  let devnull_w = Unix.openfile "/dev/null" [ Unix.O_WRONLY ] 0 in
  let pid =
    match argv with
    | [] -> Unix.close devnull; Unix.close devnull_w; 127
    | prog :: _ -> Unix.create_process_env prog (Array.of_list argv) env_arr devnull devnull_w devnull_w
  in
  (try Unix.close devnull with _ -> ());
  (try Unix.close devnull_w with _ -> ());
  let _, status = Unix.waitpid [] pid in
  match status with Unix.WEXITED n -> n | Unix.WSIGNALED n -> 128 + n | Unix.WSTOPPED n -> 128 + n

let port_of_cell cell name default =
  match Json_util.member "ports" cell with
  | Some (`Assoc f) -> (match List.assoc_opt name f with Some (`Int i) -> i | _ -> default)
  | _ -> default

let domain_of_cell cell =
  match Json_util.member "xmpp" cell with Some x -> Json_util.string_default "domain" x "" | None -> ""

let path_env () = match Sys.getenv_opt "PATH" with Some p when p <> "" -> p | _ -> "/usr/bin:/bin"

let base_env ~root ~cell_id ~cell =
  let cdir = State_store.cell_dir root cell_id in
  let iso = Cell_isolation_service.active ~cell in
  let c2s, mport = if iso then (5222, 8080) else (port_of_cell cell "xmpp_c2s" 5222, port_of_cell cell "msgboard" 8080) in
  let dsh_web = if iso then 30 + 3080 else port_of_cell cell "dsh_web" 3080 in
  let domain = domain_of_cell cell in
  let profile = match Json_util.member "dsh" cell with Some d -> Json_util.string_default "profile" d "cell" | None -> "cell" in
  [ ("PATH", path_env ()); ("HOME", Filename.concat cdir "workspace"); ("DSH_HOME", Filename.concat cdir "dsh-home");
    ("DSH_PROFILE", profile); ("AGENT_XMPP_HOST", "127.0.0.1"); ("AGENT_XMPP_PORT", string_of_int c2s);
    ("AGENT_XMPP_DOMAIN", domain); ("AGENT_XMPP_CONFIG_DIR", Filename.concat cdir "agent-xmpp");
    ("AGENT_XMPP_NAME", "cell-lead"); ("CELL_ID", cell_id);
    ("CELL_MSGBOARD_URL", "http://127.0.0.1:" ^ string_of_int mport);
    ("CELL_DSH_WEB_URL", "http://127.0.0.1:" ^ string_of_int dsh_web) ]

let port_open ~port =
  try
    let fd = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
    (try Unix.connect fd (Unix.ADDR_INET (Unix.inet_addr_loopback, port)); Unix.close fd; true with e -> Unix.close fd; raise e)
  with _ -> false

let run_dir ~root cell_id = Filename.concat (State_store.cell_dir root cell_id) "run"
let log_path ~root cell_id name = Filename.concat (run_dir ~root cell_id) (name ^ ".log")
let pid_path ~root cell_id name = Filename.concat (run_dir ~root cell_id) (name ^ ".pid")


let config_path ~root cell_id =
  Filename.concat (Filename.concat (Filename.concat (State_store.cell_dir root cell_id) "comms") "prosody") "prosody.cfg.lua"

let template_path () =
  let checkout = Option.value ~default:(Sys.getcwd ()) (Sys.getenv_opt "AGENTCTL_CHECKOUT") in
  Filename.concat (Filename.concat checkout "spec") "templates/prosody.cell.cfg.lua"

let render_config ~root ~cell_id ~cell =
  let xmpp = match Json_util.member "xmpp" cell with Some x -> x | None -> `Assoc [] in
  if Json_util.string_default "mode" xmpp "" = "shared-vhost" then (
    let dom = domain_of_cell cell in
    let shared = Filename.concat (Paths.runtime_of_root root) "xmpp-shared" in
    let acc_max = Shared_vhost_accounting_contract.accounts_max ~xmpp in
    let bytes_max = Shared_vhost_accounting_contract.bytes_max ~xmpp in
    let data = Filename.concat (Filename.concat (Filename.concat shared "data") (Msgboard_argv_contract.prosody_path_encode dom)) "" in
    State_store.rec_mkdir data;
    let inc = Filename.concat (Filename.concat shared "vhosts") (cell_id ^ ".cfg.lua") in
    State_store.rec_mkdir (Filename.dirname inc);
    let cfg = Shared_vhost_cfg_contract.render_vhost_cfg ~domain:dom ~cell_id ~data_dir:data ~accounts_max:acc_max ~bytes_max in
    let oc = open_out_gen [ Open_creat; Open_trunc; Open_wronly; Open_binary ] 0o600 inc in output_string oc cfg; close_out oc; inc)
  else
  let out = config_path ~root cell_id in
  State_store.rec_mkdir (Filename.dirname out);
  let data = Filename.concat (State_store.cell_dir root cell_id) "comms/prosody/data" in
  let pid = Filename.concat (State_store.cell_dir root cell_id) "comms/prosody/prosody.pid" in
  let iso = Cell_isolation_service.active ~cell in
  let c2s = if iso then 5222 else port_of_cell cell "xmpp_c2s" 5222 in
  let comp = if iso then 5222 + 3 else (match Json_util.member "port_base" cell with Some (`Int p) -> p | _ -> 0) + 3 in
  let domain = domain_of_cell cell in
  let cfg =
    match State_store.read_file (template_path ()) with
    | Some t ->
        t
        |> fun s -> Str.global_replace (Str.regexp_string "{{CELL_ID}}") cell_id s
        |> fun s -> Str.global_replace (Str.regexp_string "{{DOMAIN}}") domain s
        |> fun s -> Str.global_replace (Str.regexp_string "{{DATA_DIR}}") data s
        |> fun s -> Str.global_replace (Str.regexp_string "{{PIDFILE}}") pid s
        |> fun s -> Str.global_replace (Str.regexp_string "{{C2S_PORT}}") (string_of_int c2s) s
        |> fun s -> Str.global_replace (Str.regexp_string "{{COMPONENT_PORT}}") (string_of_int comp) s
    | None -> Printf.sprintf "-- generated by ocaml agentctl\nVirtualHost %S\n" domain
  in
  let oc = open_out_gen [ Open_creat; Open_trunc; Open_wronly; Open_binary ] 0o600 out in
  output_string oc cfg;
  close_out oc;
  out

let find_binary name =
  match Sys.getenv_opt name with
  | Some p when p <> "" && Sys.file_exists p -> Some p
  | _ ->
      let path = Option.value ~default:"/usr/bin:/bin" (Sys.getenv_opt "PATH") in
      String.split_on_char ':' path
      |> List.find_map (fun d ->
             let p = Filename.concat d name in
             if Sys.file_exists p && not (Sys.is_directory p) then Some p else None)

let account_path ~root cell_id = Comms_accounts_contract.accounts_path ~cell_dir:(State_store.cell_dir root cell_id)

let read_accounts ~root cell_id =
  match State_store.read_json (account_path ~root cell_id) with Ok j -> j | Error _ -> `Assoc []

let generate_password () =
  let raw = Digest.to_hex (Digest.string (string_of_float (Unix.gettimeofday ()))) in
  "cell-" ^ String.sub raw 0 18

let register_account ~root ~cell_id ~cell ~name =
  let domain = domain_of_cell cell in
  let cfg = config_path ~root cell_id in
  let accts = read_accounts ~root cell_id in
  match Comms_accounts_contract.existing_password ~accounts:accts ~name with
  | Some pw -> (pw, false)
  | None ->
      let pw = generate_password () in
      let binary = Option.value ~default:"prosodyctl" (find_binary "prosodyctl") in
      let argv = Comms_accounts_contract.register_argv ~binary ~name ~domain ~password:pw in
      let env = ("PROSODY_CONFIG", cfg) :: base_env ~root ~cell_id ~cell in
      let _rc =
        try
          run_command ~argv ~env
        with _ -> 1
      in
      let accts = Comms_accounts.accounts_update ~existing:accts ~name ~domain ~password:pw in
      State_store.atomic_write ~mode:0o600 (account_path ~root cell_id) accts;
      let sha = Digestif.SHA256.(to_hex (digest_string pw)) in
      ignore (Audit_store.append_comms root cell_id ~action:"comms.account.create" ~detail:(`Assoc [ ("jid", `String (Printf.sprintf "%s@%s" name domain)); ("password_sha256", `String sha) ]));
      (pw, true)

let ensure_accounts ~root ~cell_id ~cell names =
  List.iter (fun name -> ignore (register_account ~root ~cell_id ~cell ~name)) names

let start ~root ~cell_id ~cell =
  let status = Json_util.string_default "status" cell "" in
  if not (List.mem status [ "created"; "provisioned"; "stopped"; "active" ]) then
    Comms_commands_contract.bad_state_error ~status
  else
    let iso = Cell_isolation_service.active ~cell in
    let c2s, mport = if iso then (5222, 8080) else (port_of_cell cell "xmpp_c2s" 5222, port_of_cell cell "msgboard" 8080) in
    let xmpp = match Json_util.member "xmpp" cell with Some x -> x | None -> `Assoc [] in
    let shared_vhost = Json_util.string_default "mode" xmpp "" = "shared-vhost" in
    let budget =
      if shared_vhost then (
        let shared = Filename.concat (Paths.runtime_of_root root) "xmpp-shared" in
        let domain = domain_of_cell cell in
        let data_dir = Msgboard_argv_contract.shared_vhost_data_dir ~shared_xmpp_dir:shared ~domain in
        let rec dir_bytes p = if not (Sys.file_exists p) then 0 else if Sys.is_directory p then Sys.readdir p |> Array.to_list |> List.fold_left (fun a n -> a + dir_bytes (Filename.concat p n)) 0 else (try (Unix.stat p).st_size with _ -> 0) in
        let count_dat p = if not (Sys.file_exists p && Sys.is_directory p) then 0 else Sys.readdir p |> Array.to_list |> List.filter (fun n -> Filename.check_suffix n ".dat") |> List.length in
        let accounts = count_dat (Filename.concat data_dir "accounts") in
        let bytes = dir_bytes data_dir in
        Some (Shared_vhost_accounting_contract.budget ~accounts ~bytes ~accounts_max:(Shared_vhost_accounting_contract.accounts_max ~xmpp) ~bytes_max:(Shared_vhost_accounting_contract.bytes_max ~xmpp)))
      else None in
    let budget_fail =
      match budget with
      | Some b when not (Json_util.bool_default "ok" b false) ->
          let over = Json_util.list_default "over" b |> List.filter_map (function `String s -> Some s | _ -> None) in
          Some (Comms_commands_contract.budget_exceeded ~cell_id ~over ~accounts:(Json_util.int_default "accounts" b 0) ~accounts_max:(Json_util.int_default "accounts_max" b 0) ~bytes:(Json_util.int_default "bytes" b 0) ~bytes_max:(Json_util.int_default "bytes_max" b 0))
      | _ -> None
    in
    match budget_fail with
    | Some err ->
        ignore (Audit_store.append_cell root cell_id ~action:"budget_exceeded" ~detail:(`Assoc [ ("scope", `String "shared-vhost"); ("budget", match budget with Some b -> b | None -> `Assoc []) ]));
        err
    | None ->
    let already_open = if shared_vhost then false else if iso then false else port_open ~port:c2s in
    if already_open then
      Comms_commands_contract.port_in_use_error ~port:c2s
    else
      let cfg = if shared_vhost then render_config ~root ~cell_id ~cell else render_config ~root ~cell_id ~cell in
      let prosody = match find_binary "prosody" with Some p -> p | None -> "prosody" in
      let env = base_env ~root ~cell_id ~cell in
      State_store.rec_mkdir (run_dir ~root cell_id);
      let supervisor_pid =
        if iso then (
          let services = if shared_vhost then [] else [ ("prosody", [ prosody; "--config"; cfg; "-F" ]) ] in
          let services =
            match Msgboard_service.argv_for ~root ~cell with
            | None -> services
            | Some mb ->
                let data = Msgboard_service.board_data_dir ~root ~cell_id in
                State_store.rec_mkdir data;
                if not (Sys.file_exists (Filename.concat data "board.db")) then
                  ignore (Cell_provision_service.run_command (Array.of_list (mb @ [ "init"; "--data-dir"; data ])));
                services @ [ ("msgboard", mb @ [ "serve"; "--data-dir"; data; "--host"; "127.0.0.1"; "--port"; string_of_int mport ]) ]
          in
          let run = run_dir ~root cell_id in
          let cdir = State_store.cell_dir root cell_id in
          let sup = Supervisor_service.spawn ~env:(Some env) ~root ~cell_id ~services in
          ignore (cdir, run, sup);
          sup)
        else (
          let pid =
            try
              Host_executor.spawn_detached_env ~argv:(Cell_isolation_service.wrap ~cell_id ~cell [ prosody; "--config"; cfg; "-F" ])
                ~env ~log_path:(log_path ~root cell_id "prosody")
                ~pidfile:(pid_path ~root cell_id "prosody")
            with _ -> 0
          in pid)
      in
      let wait_port p = if iso then let deadline = Unix.gettimeofday () +. 20.0 in let rec loop () = if Cell_probe_service.port_open ~root ~cell_id ~port:p ~host:"127.0.0.1" ~timeout:0.5 then true else if Unix.gettimeofday () >= deadline then false else (Unix.sleepf 0.25; loop ()) in loop () else Host_executor.wait_port ~port:p ~secs:20.0 () in
      let ok = if shared_vhost then true else wait_port c2s in
      if not ok then Json_util.error "comms_failed" (Printf.sprintf "prosody did not open %d in 20s" c2s)
      else (
        let mb_ok = match Msgboard_service.argv_for ~root ~cell with
          | None -> true
          | Some _ -> if iso then wait_port mport else (ignore (Msgboard_service.start ~root ~cell_id ~cell); true)
        in
        if not mb_ok then Json_util.error "comms_failed" (Printf.sprintf "msgboard did not open %d" mport) else
        let started = ref [] in
        started := [ ("prosody", `Assoc [ ("c2s_port", `Int c2s); ("domain", `String (domain_of_cell cell)) ]) ];
        started := !started @ [ ("msgboard", `Assoc [ ("port", `Int mport); ("operator_token", `String (Filename.concat (Msgboard_service.board_data_dir ~root ~cell_id) "operator.token")) ]) ];
        started := !started @ [ ("supervisor_pid", `Int supervisor_pid) ];
        let accounts_error = ref None in
        (try ensure_accounts ~root ~cell_id ~cell [ "cell-lead"; "cell-controller" ];
             let lead_tok = Msgboard_service.issue_agent_token ~root ~cell_id ~agent_name:"cell-lead" in
             let ctl_tok = Msgboard_service.issue_agent_token ~root ~cell_id ~agent_name:"cell-controller" in
             started := !started @ [ ("msgboard_tokens", `Assoc [ ("cell-lead", `Bool (lead_tok <> None)); ("cell-controller", `Bool (ctl_tok <> None)) ]) ]
         with e -> accounts_error := Some (Printexc.to_string e));
        (match !accounts_error with Some e -> started := !started @ [ ("accounts_error", `String e) ] | None -> ());
        let started = `Assoc !started in
        let updated = Comms_commands_contract.active_status_update ~cell ~last_activity:(Json_util.now_iso ()) in
        let updated = match updated with
          | `Assoc f -> `Assoc (("isolation", Cell_isolation_service.record ~cell:updated) :: List.remove_assoc "isolation" f)
          | _ -> updated
        in
        State_store.write_cell root cell_id updated;
        ignore (Audit_store.append_cell root cell_id ~action:"comms.start" ~detail:started);
        ignore (Audit_store.append_comms root cell_id ~action:"comms.start" ~detail:(`Assoc [ ("c2s_port", `Int c2s); ("msgboard", `Int mport) ]));
        `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("started", started) ])

let stop ~root ~cell_id ~cell =
  let stopped = Supervisor_service.stop_supervisor ~root ~cell_id in
  let updated = if Json_util.string_default "status" cell "" = "active" then Comms_commands_contract.stopped_status_update ~cell else cell in
  if updated != cell then State_store.write_cell root cell_id updated;
  ignore (Audit_store.append_cell root cell_id ~action:"comms.stop" ~detail:(`Assoc [ ("stopped", `List (List.map (fun p -> `Int p) stopped)) ]));
  ignore (Audit_store.append_comms root cell_id ~action:"comms.stop" ~detail:(`Assoc [ ("stopped", `List (List.map (fun p -> `Int p) stopped)) ]));
  Comms_commands_contract.stop_response ~cell_id ~stopped
