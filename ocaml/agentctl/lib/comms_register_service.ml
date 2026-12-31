(** P2 real comms account registration and shared-vhost helpers. *)

let shared_root ~root = Filename.concat (Paths.runtime_of_root root) "xmpp-shared"

let shared_cfg ~root ~cell_id = Filename.concat (Filename.concat (shared_root ~root) "vhosts") (cell_id ^ ".cfg.lua")

let render_shared_vhost ~root ~cell_id ~cell =
  let dom = Comms_service.domain_of_cell cell in
  let shared = shared_root ~root in
  let xmpp = match Json_util.member "xmpp" cell with Some x -> x | None -> `Assoc [] in
  let acc_max = Shared_vhost_accounting_contract.accounts_max ~xmpp in
  let bytes_max = Shared_vhost_accounting_contract.bytes_max ~xmpp in
  let data = Filename.concat (Filename.concat (Filename.concat shared "data") (Msgboard_argv_contract.prosody_path_encode dom)) "" in
  State_store.rec_mkdir data;
  let inc = shared_cfg ~root ~cell_id in
  State_store.rec_mkdir (Filename.dirname inc);
  let cfg = Shared_vhost_cfg_contract.render_vhost_cfg ~domain:dom ~cell_id ~data_dir:data ~accounts_max:acc_max ~bytes_max in
  let oc = open_out_gen [ Open_creat; Open_trunc; Open_wronly; Open_binary ] 0o600 inc in
  output_string oc cfg;
  close_out oc;
  inc

let register ~root ~cell_id ~cell ~name =
  if name = "" then Json_util.error "usage" "agentctl: --name required"
  else
    let shared_vhost =
      match Json_util.member "xmpp" cell with
      | Some x -> Json_util.string_default "mode" x "" = "shared-vhost"
      | None -> false
    in
    let shared_cfg = Filename.concat (shared_root ~root) "prosody.cfg.lua" in
    if shared_vhost && not (Sys.file_exists shared_cfg) then
      Json_util.error "bad_state" "shared-vhost config not rendered; run cell comms shared-vhost render first"
    else
    let cfg = if shared_vhost then shared_cfg else Comms_service.config_path ~root cell_id in
    let budget_fail =
      if shared_vhost then (
        let bcheck = Shared_vhost_accounting_contract.budget_for_cell ~root ~cell in
        let accounts = Json_util.int_default "accounts" bcheck 0 in
        let accounts_max = Json_util.int_default "accounts_max" bcheck 0 in
        let at_cap = accounts_max > 0 && accounts >= accounts_max in
        let ok = Json_util.bool_default "ok" bcheck true in
        if (not ok) || at_cap then (
          let over = match Json_util.member "over" bcheck with Some (`List l) -> List.filter_map (function `String s -> Some s | _ -> None) l | _ -> [] in
          let over = if at_cap && not (List.mem "accounts" over) then over @ [ "accounts" ] else over in
          let bytes = Json_util.int_default "bytes" bcheck 0 in
          let bytes_max = Json_util.int_default "bytes_max" bcheck 0 in
          ignore (Audit_store.append_cell root cell_id ~action:"budget_exceeded" ~detail:(`Assoc ([ ("scope", `String "shared-vhost-account"); ("over", `List (List.map (fun s -> `String s) over)); ("accounts", `Int accounts); ("accounts_max", `Int accounts_max); ("bytes", `Int bytes); ("bytes_max", `Int bytes_max); ("ok", `Bool ok) ])));
          Some (Json_util.error "budget_exceeded" (Printf.sprintf "shared-vhost budget exceeded (%s): accounts %d/%d, bytes %d/%d" (String.concat ", " over) accounts accounts_max bytes bytes_max)))
        else None)
      else None
    in
    match budget_fail with
    | Some err -> err
    | None ->
    if not (Sys.file_exists cfg) then Json_util.error "bad_state" "comms not rendered yet; run cell comms start first"
    else
      let domain = Comms_service.domain_of_cell cell in
      let pw = Comms_service.generate_password () in
      let binary = Option.value ~default:"prosodyctl" (Comms_service.find_binary "prosodyctl") in
      let env = ("PROSODY_CONFIG", cfg) :: Comms_service.base_env ~root ~cell_id ~cell in
      let rc = Comms_service.run_command ~argv:[ binary; "register"; name; domain; pw ] ~env in
      if rc <> 0 then Json_util.error "comms_failed" "prosodyctl register failed"
      else (
        let accts = Comms_service.read_accounts ~root cell_id in
        let accts = Comms_accounts.accounts_update ~existing:accts ~name ~domain ~password:pw in
        State_store.atomic_write ~mode:0o600 (Comms_service.account_path ~root cell_id) accts;
        let jid = Comms_accounts.jid ~name ~domain in
        let detail = Comms_accounts.audit_detail ~jid ~password:pw in
        ignore (Audit_store.append_cell root cell_id ~action:"comms.account.create" ~detail);
        ignore (Audit_store.append_comms root cell_id ~action:"comms.account.create" ~detail);
        Comms_accounts.register_response ~jid)

let audit ~root ~cell_id =
  let cdir = State_store.cell_dir root cell_id in
  let cell = match State_store.read_cell root cell_id with Ok c -> c | Error _ -> `Assoc [ ("id", `String cell_id) ] in
  let data = Filename.concat (Filename.concat (Filename.concat cdir "comms") "msgboard") "board-data" in
  let leaks = ref [] in
  let rel p =
    let prefix = cdir ^ "/" in
    if String.length p > String.length prefix && String.sub p 0 (String.length prefix) = prefix then String.sub p (String.length prefix) (String.length p - String.length prefix) else p
  in
  let rec walk p =
    if Sys.file_exists p && Sys.is_directory p then Array.iter (fun n -> walk (Filename.concat p n)) (Sys.readdir p)
    else if Sys.file_exists p && not (Sys.is_directory p) then (
      match State_store.read_file p with
      | Some s when String.length s > 0 && Token_leak_audit.has_token s -> leaks := Token_leak_audit.file_hit ~file:(rel p) :: !leaks
      | _ -> ())
  in
  walk data;
  let _, mport = if Cell_isolation_service.active ~cell then (5222, 8080) else (Cell_lifecycle_service.port_of_cell cell "xmpp_c2s" 5222, Cell_lifecycle_service.port_of_cell cell "msgboard" 8080) in
  let tok = Msgboard_service.operator_token ~root ~cell_id in
  (match tok with
  | None -> ()
  | Some tok ->
      let auth = [ ("Authorization", "Bearer " ^ tok) ] in
      let req = Msgboard_service.request_for_cell ~root ~cell_id ~cell ~port:mport ~method_:"GET" ~path:"/v1/channels" ~headers:auth ~body:None in
      (try
         let chans = Yojson.Safe.from_string req.Dsh_api.body in
         let chlist = match Json_util.member "channels" chans with Some (`List l) -> l | _ -> [] in
         List.iter
           (fun chname ->
             match List.find_opt (fun c -> Json_util.string_default "name" c "" = chname) chlist with
             | Some ch -> (
                 match Json_util.string_opt "id" ch with
                 | Some chid ->
                     let r = Msgboard_service.request_for_cell ~root ~cell_id ~cell ~port:mport ~method_:"GET" ~path:(Printf.sprintf "/v1/channels/%s/messages?limit=200" chid) ~headers:auth ~body:None in
                     (try
                        let dataj = Yojson.Safe.from_string r.Dsh_api.body in
                        let msgs = match Json_util.member "messages" dataj with Some (`List l) -> l | _ -> [] in
                        List.iter
                          (fun m ->
                            let text = match Json_util.string_opt "text" m with Some t when t <> "" -> t | _ -> (match Json_util.string_opt "body" m with Some b -> b | None -> "") in
                            if Token_leak_audit.has_token text then
                              leaks := Token_leak_audit.hit ~channel:chname ~message_id:(Option.value ~default:"" (Json_util.string_opt "id" m)) :: !leaks)
                          msgs
                      with _ -> ())
                 | None -> ())
             | None -> ())
           Token_leak_audit.scanned_channels
       with _ -> ()));
  let leaks = List.rev !leaks in
  let count = List.length leaks in
  if count > 0 then ignore (Audit_store.append_comms root cell_id ~action:"comms.token_leak" ~detail:(Token_leak_audit.audit_detail ~leaks));
  Token_leak_audit.response ~cell_id ~leaks
