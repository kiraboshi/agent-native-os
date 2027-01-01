(** OCaml agentctl CLI for the pure/read-only migration surface. *)

open Cmdliner

let version = "0.1.0"

let print_json j = print_endline (Json_util.py_pretty j)

let fail code msg =
  Printf.eprintf "%s\n%!" (Yojson.Safe.to_string (Json_util.error code msg));
  exit 1

let print_cell_result j =
  if Json_util.bool_default "ok" j true then (print_json j; 0)
  else (Printf.eprintf "%s\n%!" (Yojson.Safe.to_string j); 1)

let cell_list root =
  print_json (Cell_state.list_from_root root);
  0

let cell_show root cid =
  match State_store.read_cell root cid with
  | Ok j -> print_json j; 0
  | Error e -> fail "no_such_cell" e

let cell_audit root cid =
  match Cell_audit_service.verify ~root ~cell_id:cid with
  | Error e -> fail "no_such_cell" e
  | Ok (out, ok) ->
      print_json out;
      if ok then 0 else 1

let cell_mirror root args socket timeout =
  let sub, cid =
    match args with
    | [] -> (None, None)
    | [ a ] when String.starts_with ~prefix:"c-" a -> (None, Some a)
    | [ a ] -> (Some a, None)
    | a :: b :: _ when String.starts_with ~prefix:"c-" a -> (Some b, Some a)
    | a :: b :: _ -> (Some a, Some b)
  in
  let sub = Option.value ~default:"status" sub in
  if sub = "listen" then (print_json (Cell_mirror_service.listen ~root ~socket ~timeout); 0)
  else
  let cid = match cid with Some c -> c | None -> fail "no_such_cell" "cell id required" in
  (match Cell_mirror_service.status ~root ~cell_id:cid with
  | Ok j -> print_json j; 0
  | Error e -> fail "no_such_cell" e)

let cell_quota_show root args =
  let non_cid = List.filter (fun a -> not (String.starts_with ~prefix:"c-" a)) args in
  let cid = List.find_opt (fun a -> String.starts_with ~prefix:"c-" a) args in
  let sub =
    match non_cid with
    | "proxy" :: "stop" :: _ -> Some "proxy-stop"
    | s :: _ -> Some s
    | [] -> None
  in
  let sub = Option.value ~default:"show" sub in
  let cid = match cid with Some c -> c | None -> fail "no_such_cell" "cell id required" in
  match State_store.read_cell root cid with
  | Error e -> fail "no_such_cell" e
  | Ok cell -> (
      match sub with
      | "show" -> print_json (Cell_quota_service.show ~root ~cell_id:cid ~cell); 0
      | "reset" -> print_json (Cell_quota_service.reset ~root ~cell_id:cid); 0
      | "proxy" -> let j = Cell_quota_service.proxy ~root ~cell_id:cid ~cell in print_json j; if Json_util.bool_default "ok" j false then 0 else 1
      | "proxy-stop" | "stop" -> print_json (`Assoc [ ("ok", `Bool true); ("cell", `String cid); ("stopped", `Bool (Cell_quota_service.stop ~root ~cell_id:cid)) ]); 0
      | _ -> fail "quota_error" "agentctl cell quota: show|reset|proxy")

let cell_quota_proxy root cid =
  match State_store.read_cell root cid with
  | Error e -> fail "no_such_cell" e
  | Ok cell ->
      let j = Quota_proxy_service.start ~root ~cell_id:cid ~cell in
      print_json j;
      if Json_util.bool_default "started" j false then 0 else 1

let cell_quota_stop root cid =
  let stopped = Quota_proxy_service.stop ~root ~cell_id:cid in
  print_json (`Assoc [ ("ok", `Bool true); ("cell", `String cid); ("stopped", `Bool stopped) ]);
  0

let cell_quota_reset root cid =
  print_json (Quota_proxy_service.reset ~root ~cell_id:cid);
  0


let cell_init_spec _root out force =
  match Cell_init_spec_service.init_spec ~out ~force with
  | Ok j -> print_json j; 0
  | Error (`Exists path) -> fail "exists" (path ^ " exists (use --force)")
let cell_init_spec_out_arg = Arg.(value & opt (some string) None & info [ "out" ] ~docv:"PATH")
let cell_init_spec_force_arg = Arg.(value & flag & info [ "force" ] ~doc:"Overwrite an existing spec")
let cell_init_spec_root_arg = Arg.(value & opt string "" & info [ "root" ] ~docv:"DIR" ~doc:"Controller state root")
let cell_init_spec_t = Term.(const cell_init_spec $ cell_init_spec_root_arg $ cell_init_spec_out_arg $ cell_init_spec_force_arg)

let cell_create root spec_path =
  let text = match spec_path with Some p -> (match State_store.read_file p with Some t -> t | None -> fail "spec_invalid" ("cannot read spec: " ^ p)) | None -> Spec.default_toml in
  let spec = Spec.parse text in
  match Cell_create.create ~root ~euid:(Unix.geteuid ()) ~egid:(Unix.getegid ()) spec with
  | Ok cell ->
      if spec.account_tier = "service-account" && Unix.geteuid () <> 0 then (
        let cid = Json_util.string_default "id" cell "" in
        Printf.eprintf
          "NEEDS_ROOT: service-account cells need the provisioning step:\n  sudo %s/scripts/provision-cell.sh --apply --cell %s\nThen: agentctl cell provision %s --check\n%!"
          root cid cid;
        print_json cell;
        3)
      else (print_json cell; 0)
  | Error (`Spec_invalid errs) -> fail "spec_invalid" (String.concat "; " errs)
  | Error (`Alloc_exhausted e) -> fail "alloc_exhausted" e

let cell_status_once root cid =
  match Cell_status.status_view ~root ~cell_id:cid () with
  | Ok j -> print_json j; 0
  | Error e -> fail "no_such_cell" e
let cell_status root cid watch interval max_ticks =
  if not watch then cell_status_once root cid
  else
    let rec loop n =
      let rc = cell_status_once root cid in
      flush stdout;
      if max_ticks >= 0 && n + 1 >= max_ticks then rc
      else (Unix.sleepf interval; loop (n + 1))
    in
    (try loop 0 with Sys.Break -> 0)
let cell_status_watch_arg = Arg.(value & flag & info [ "watch" ] ~doc:"Poll cell status")
let cell_status_interval_arg = Arg.(value & opt float 2.0 & info [ "interval" ] ~docv:"SECONDS")
let cell_status_max_ticks_arg = Arg.(value & opt int (-1) & info [ "max-ticks" ] ~docv:"N")

let cell_gc root apply =
  let now = Json_util.now_iso () in
  let j = Cell_status.gc_candidates ~root ~now in
  let reaps =
    match Json_util.member "reap" j with
    | Some (`List xs) -> List.filter_map (fun x -> Json_util.string_opt "cell" x) xs
    | _ -> []
  in
  if apply then
    List.iter
      (fun cid ->
        ignore (Cell_create.destroy ~root ~cell_id:cid ~confirm:(Some cid) ~yes:true))
      reaps;
  let j =
    if apply then
      match j with
      | `Assoc f -> `Assoc (List.map (fun (k, v) -> if k = "dry_run" then (k, `Bool false) else (k, v)) f)
      | _ -> j
    else j
  in
  print_json j;
  0

let cell_destroy root cid confirm yes =
  match Cell_create.destroy ~root ~cell_id:cid ~confirm ~yes with
  | Ok j -> print_json j; 0
  | Error (`Confirm e) -> Printf.eprintf "%s\n%!" (Yojson.Safe.to_string e); 2
  | Error (`No_cell e) -> fail "no_such_cell" e

let cell_id_arg = Arg.(required & pos 0 (some string) None & info [] ~docv:"CELL_ID")
let root_arg_cell = Arg.(value & opt string "" & info [ "root" ] ~docv:"DIR" ~doc:"Controller state root")
let cell_start root cid = print_cell_result (Cell_lifecycle_service.start ~root ~cell_id:cid)

let cell_stop root cid =
  (match State_store.read_cell root cid with
  | Error e -> fail "no_such_cell" e
  | Ok _ ->
      print_json (Dsh_lifecycle_service.stop ~root ~cell_id:cid);
      (match State_store.read_cell root cid with
      | Ok cell -> print_json (Comms_service.stop ~root ~cell_id:cid ~cell)
      | Error _ -> ()));
  let j = Cell_lifecycle_service.stop ~root ~cell_id:cid in
  print_json j;
  if Json_util.bool_default "ok" j false then 0 else 1

let cell_start_t = Term.(const cell_start $ root_arg_cell $ cell_id_arg)
let cell_stop_t = Term.(const cell_stop $ root_arg_cell $ cell_id_arg)

let dsh_start root cid = print_cell_result (Dsh_lifecycle_service.start ~root ~cell_id:cid)
let dsh_stop root cid = print_cell_result (Dsh_lifecycle_service.stop ~root ~cell_id:cid)
let cell_dsh_start_t = Term.(const dsh_start $ root_arg_cell $ cell_id_arg)
let cell_dsh_stop_t = Term.(const dsh_stop $ root_arg_cell $ cell_id_arg)

let dsh_init root cid install =
  match State_store.read_cell root cid with Error e -> fail "no_such_cell" e | Ok cell ->
    let j = Dsh_profile_service.init ~install ~root ~cell_id:cid ~cell () in
    print_json j;
    if Json_util.int_default "install_rc" j 0 = 0 then 0 else 1
let cell_dsh_init_install_arg = Arg.(value & flag & info [ "install" ] ~doc:"Run dsh plugin install (pnpm)")
let cell_dsh_init_t = Term.(const dsh_init $ root_arg_cell $ cell_id_arg $ cell_dsh_init_install_arg)

let dsh_session root cid = print_cell_result (Dsh_service.session ~root ~cell_id:cid)
let dsh_prompt root cid text session mode = print_cell_result (Dsh_service.prompt ~root ~cell_id:cid ~text ~mode ~session_id:session)

let dsh_text_arg = Arg.(value & opt string "" & info [ "text" ] ~docv:"TEXT")
let dsh_session_opt_arg = Arg.(value & opt (some string) None & info [ "session" ] ~docv:"SESSION_ID")
let dsh_mode_arg = Arg.(value & opt string "queue" & info [ "mode" ] ~docv:"MODE")
let cell_dsh_session_t = Term.(const dsh_session $ root_arg_cell $ cell_id_arg)
let cell_dsh_prompt_t = Term.(const dsh_prompt $ root_arg_cell $ cell_id_arg $ dsh_text_arg $ dsh_session_opt_arg $ dsh_mode_arg)

let cell_bootstrap root cid only online_timeout skip_online_wait =
  print_cell_result (Cell_bootstrap_service.run ~root ~cell_id:cid ~only ~online_timeout ~skip_online_wait ())

let bootstrap_only_arg = Arg.(value & opt (some string) None & info [ "only" ] ~docv:"STEPS")
let bootstrap_online_timeout_arg = Arg.(value & opt float 60.0 & info [ "online-timeout" ] ~docv:"SECONDS")
let bootstrap_skip_online_wait_arg = Arg.(value & flag & info [ "skip-online-wait" ] ~doc:"Skip waiting for cell.online")
let cell_bootstrap_t = Term.(const cell_bootstrap $ root_arg_cell $ cell_id_arg $ bootstrap_only_arg $ bootstrap_online_timeout_arg $ bootstrap_skip_online_wait_arg)

let cell_doctor root =
  let j = Cell_doctor_service.run ~root () in
  print_json j;
  if Json_util.bool_default "ok" j false then 0 else 1

let cell_fleet root _sub watch interval max_ticks =
  let r = if watch then Cell_fleet_service.watch ~root ~interval ~max_ticks else Cell_fleet_service.status ~root () in
  print_json r;
  0

let cell_doctor_t = Term.(const cell_doctor $ root_arg_cell)
let cell_fleet_watch_arg = Arg.(value & flag & info [ "watch" ] ~doc:"Poll fleet status")
let cell_fleet_interval_arg = Arg.(value & opt float 2.0 & info [ "interval" ] ~docv:"SECONDS")
let cell_fleet_max_ticks_arg = Arg.(value & opt int (-1) & info [ "max-ticks" ] ~docv:"N")
let cell_fleet_sub_arg = Arg.(value & pos 0 (some string) None & info [] ~docv:"SUB")
let cell_fleet_t = Term.(const cell_fleet $ root_arg_cell $ cell_fleet_sub_arg $ cell_fleet_watch_arg $ cell_fleet_interval_arg $ cell_fleet_max_ticks_arg)

let cell_provision root cid mode =
  let j = Cell_provision_service.run ~root ~cell_id:cid ~mode in
  print_cell_result j

let provision_mode_arg = Arg.(value & opt string "check" & info [ "mode" ] ~docv:"MODE")
let cell_provision_t = Term.(const cell_provision $ root_arg_cell $ cell_id_arg $ provision_mode_arg)

let cell_evidence root cid = print_cell_result (Evidence_collect_service.run ~root ~cell_id:cid)

let cell_evidence_t = Term.(const cell_evidence $ root_arg_cell $ cell_id_arg)

let cell_exec root cid _cmd =
  let argv = Array.to_list Sys.argv in
  let cmd =
    let rec after = function
      | [] -> []
      | "--" :: rest -> rest
      | _ :: rest -> after rest
    in
    after argv
  in
  let j = Cell_exec_service.run ~root ~cell_id:cid ~cmd in
  print_json j;
  if Json_util.bool_default "ok" j false then 0 else 1

let exec_cmd_arg = Arg.(value & pos_all string [] & info [] ~docv:"COMMAND")
let cell_exec_t = Term.(const cell_exec $ root_arg_cell $ cell_id_arg $ exec_cmd_arg)

let comms_start root cid xmpp =
  match State_store.read_cell root cid with
  | Error e -> fail "no_such_cell" e
  | Ok cell ->
      let cell =
        if xmpp = Some "shared-vhost" then (
          let updated =
            match cell with
            | `Assoc f ->
                let x = match List.assoc_opt "xmpp" f with Some (`Assoc xf) -> xf | _ -> [] in
                let x = ("mode", `String "shared-vhost") :: List.remove_assoc "mode" x in
                `Assoc (("xmpp", `Assoc x) :: List.remove_assoc "xmpp" f)
            | _ -> cell
          in
          State_store.write_cell root cid updated;
          updated)
        else cell
      in
      print_cell_result (Comms_service.start ~root ~cell_id:cid ~cell)

let comms_stop root cid =
  match State_store.read_cell root cid with
  | Error e -> fail "no_such_cell" e
  | Ok cell -> print_json (Comms_service.stop ~root ~cell_id:cid ~cell); 0

let comms_status root cid =
  match State_store.read_cell root cid with
  | Error e -> fail "no_such_cell" e
  | Ok cell ->
      let iso = Cell_isolation_service.active ~cell in
      let c2s, mport = Cell_lifecycle_service.comms_ports ~cell in
      let p_open, m_open =
        if iso then
          (Cell_probe_service.port_open ~root ~cell_id:cid ~port:c2s ~host:"127.0.0.1" ~timeout:0.5,
           Cell_probe_service.port_open ~root ~cell_id:cid ~port:mport ~host:"127.0.0.1" ~timeout:0.5)
        else (Cell_lifecycle_service.port_open ~port:c2s, Cell_lifecycle_service.port_open ~port:mport)
      in
      let j = Comms_commands_contract.status_response ~cell_id:cid ~isolated:iso ~prosody_port:c2s ~prosody_open:p_open ~msgboard_port:mport ~msgboard_open:m_open in
      let j =
        if not m_open then j
        else
          match Cell_probe_service.http_get ~root ~cell_id:cid ~port:mport ~path:"/v1/health" ~timeout:3.0 ~token:(if iso then Some (Cell_probe_service.token ()) else None) with
          | Ok health -> (
              match j with
              | `Assoc f ->
                  `Assoc
                    (List.map
                       (fun (k, v) ->
                         if k = "msgboard" then
                           match v with `Assoc mf -> (k, `Assoc (mf @ [ ("health", health) ])) | _ -> (k, v)
                         else (k, v))
                       f)
              | _ -> j)
          | Error e -> (
              match j with
              | `Assoc f ->
                  `Assoc
                    (List.map
                       (fun (k, v) ->
                         if k = "msgboard" then
                           match v with `Assoc mf -> (k, `Assoc (mf @ [ ("health_error", `String e) ])) | _ -> (k, v)
                         else (k, v))
                       f)
              | _ -> j)
      in
      print_json j;
      0

let comms_start_xmpp_arg = Arg.(value & opt (some string) None & info [ "xmpp" ] ~docv:"MODE")
let comms_start_t = Term.(const comms_start $ root_arg_cell $ cell_id_arg $ comms_start_xmpp_arg)
let comms_stop_t = Term.(const comms_stop $ root_arg_cell $ cell_id_arg)
let comms_status_t = Term.(const comms_status $ root_arg_cell $ cell_id_arg)

let comms_snapshot root cid =
  print_json (Comms_snapshot_service.run ~root ~cell_id:cid);
  0

let comms_snapshot_t = Term.(const comms_snapshot $ root_arg_cell $ cell_id_arg)

let comms_register root cid name =
  match State_store.read_cell root cid with Error e -> fail "no_such_cell" e | Ok cell -> print_cell_result (Comms_register_service.register ~root ~cell_id:cid ~cell ~name)

let comms_audit root cid = print_json (Comms_register_service.audit ~root ~cell_id:cid); 0
let shared_vhost root mode = print_json (Shared_vhost_service.run ~root ~mode); 0
let shared_vhost_mode_arg = Arg.(value & opt string "status" & info [ "mode" ] ~docv:"MODE")
let shared_vhost_t = Term.(const shared_vhost $ root_arg_cell $ shared_vhost_mode_arg)

let comms_shared_vhost root mode _cid =
  let j = Shared_vhost_service.run ~root ~mode in
  print_json j;
  (match mode with
  | "check" -> if Json_util.bool_default "ok" j false then 0 else 1
  | "status" | "render" | "start" | "stop" -> 0
  | _ -> 1)
let comms_name_arg = Arg.(value & opt string "" & info [ "name" ] ~docv:"NAME")
let comms_shared_mode_arg = Arg.(value & pos 0 string "status" & info [] ~docv:"MODE")
let comms_shared_cell_arg = Arg.(value & pos 1 (some string) None & info [] ~docv:"CELL_ID")
let comms_register_t = Term.(const comms_register $ root_arg_cell $ cell_id_arg $ comms_name_arg)
let comms_audit_t = Term.(const comms_audit $ root_arg_cell $ cell_id_arg)
let comms_shared_vhost_t = Term.(const comms_shared_vhost $ root_arg_cell $ comms_shared_mode_arg $ comms_shared_cell_arg)

let comms_msgboard_start root cid =
  match State_store.read_cell root cid with Error e -> fail "no_such_cell" e | Ok cell -> print_cell_result (Msgboard_service.start ~root ~cell_id:cid ~cell)
let comms_msgboard_stop root cid =
  print_json (`Assoc [ ("ok", `Bool true); ("cell", `String cid); ("stopped", `Bool (Msgboard_service.stop ~root ~cell_id:cid)) ]); 0
let comms_msgboard_start_t = Term.(const comms_msgboard_start $ root_arg_cell $ cell_id_arg)
let comms_msgboard_stop_t = Term.(const comms_msgboard_stop $ root_arg_cell $ cell_id_arg)

let cell_comms_cmd =
  let info = Cmd.info "comms" ~doc:"Manage cell comms services." in
  Cmd.group info
    [ Cmd.v (Cmd.info "start" ~doc:"Start cell comms services.") comms_start_t;
      Cmd.v (Cmd.info "stop" ~doc:"Stop cell comms services.") comms_stop_t;
      Cmd.v (Cmd.info "status" ~doc:"Show cell comms status.") comms_status_t;
      Cmd.v (Cmd.info "snapshot" ~doc:"Capture a comms snapshot.") comms_snapshot_t;
      Cmd.v (Cmd.info "msgboard-start" ~doc:"Start the cell messageboard.") comms_msgboard_start_t;
      Cmd.v (Cmd.info "msgboard-stop" ~doc:"Stop the cell messageboard.") comms_msgboard_stop_t;
      Cmd.v (Cmd.info "register" ~doc:"Register a cell XMPP account.") comms_register_t;
      Cmd.v (Cmd.info "audit" ~doc:"Audit comms token leaks.") comms_audit_t;
      Cmd.v (Cmd.info "shared-vhost" ~doc:"Inspect or render shared-vhost config.") comms_shared_vhost_t;
      Cmd.v (Cmd.info "shared-vhost-lifecycle" ~doc:"Run shared-vhost lifecycle.") shared_vhost_t ]

let cell_dsh_cmd =
  let info = Cmd.info "dsh" ~doc:"Run cell DSH operations." in
  Cmd.group info
    [ Cmd.v (Cmd.info "init" ~doc:"Materialize the cell DSH profile.") cell_dsh_init_t;
      Cmd.v (Cmd.info "start" ~doc:"Start the cell DSH service.") cell_dsh_start_t;
      Cmd.v (Cmd.info "stop" ~doc:"Stop the cell DSH service.") cell_dsh_stop_t;
      Cmd.v (Cmd.info "session" ~doc:"Create or reuse the cell root DSH session.") cell_dsh_session_t;
      Cmd.v (Cmd.info "prompt" ~doc:"Send a prompt to the cell root DSH session.") cell_dsh_prompt_t ]

let cell_list_t = Term.(const cell_list $ root_arg_cell)
let cell_show_t = Term.(const cell_show $ root_arg_cell $ cell_id_arg)
let cell_audit_t = Term.(const cell_audit $ root_arg_cell $ cell_id_arg)
let cell_mirror_args_arg = Arg.(value & pos_all string [] & info [] ~docv:"CELL_ID_OR_SUB")
let cell_mirror_socket_arg = Arg.(value & opt (some string) None & info [ "mirror-socket" ] ~docv:"PATH")
let cell_mirror_timeout_arg = Arg.(value & opt float 0.0 & info [ "timeout" ] ~docv:"SECONDS")
let cell_mirror_t = Term.(const cell_mirror $ root_arg_cell $ cell_mirror_args_arg $ cell_mirror_socket_arg $ cell_mirror_timeout_arg)
let cell_quota_args_arg = Arg.(value & pos_all string [] & info [] ~docv:"CELL_ID_OR_SUB")
let cell_quota_t = Term.(const cell_quota_show $ root_arg_cell $ cell_quota_args_arg)
let cell_quota_proxy_t = Term.(const cell_quota_proxy $ root_arg_cell $ cell_id_arg)
let cell_quota_stop_t = Term.(const cell_quota_stop $ root_arg_cell $ cell_id_arg)
let cell_quota_reset_t = Term.(const cell_quota_reset $ root_arg_cell $ cell_id_arg)
let spec_arg = Arg.(value & opt (some string) None & info [ "spec" ] ~docv:"FILE" ~doc:"cell.toml")
let cell_create_t = Term.(const cell_create $ root_arg_cell $ spec_arg)
let cell_status_t = Term.(const cell_status $ root_arg_cell $ cell_id_arg $ cell_status_watch_arg $ cell_status_interval_arg $ cell_status_max_ticks_arg)
let apply_arg = Arg.(value & flag & info [ "apply" ] ~doc:"Actually reap expired cells")
let cell_gc_t = Term.(const cell_gc $ root_arg_cell $ apply_arg)
let confirm_arg = Arg.(value & opt (some string) None & info [ "confirm" ] ~docv:"CELL_ID")
let yes_arg = Arg.(value & flag & info [ "yes" ] ~doc:"Skip confirmation")
let cell_destroy_t = Term.(const cell_destroy $ root_arg_cell $ cell_id_arg $ confirm_arg $ yes_arg)


let cell_snapshot root cid force =
  match Cell_snapshot_service.snapshot ~root ~cell_id:cid ~force with
  | Ok j -> print_json j; 0
  | Error e -> (
      match String.index_opt e ':' with
      | Some i when List.mem (String.sub e 0 i) [ "audit_unverified"; "mirror_lag" ] ->
          fail (String.sub e 0 i) (String.trim (String.sub e (i + 1) (String.length e - i - 1)))
      | _ -> fail "snapshot_error" e)
let cell_force_arg = Arg.(value & flag & info [ "force" ] ~doc:"Force snapshot")
let cell_snapshot_t = Term.(const cell_snapshot $ root_arg_cell $ cell_id_arg $ cell_force_arg)


let cell_clone root cid to_spec force =
  match Cell_clone_service.clone ~root ~source_id:cid ~target_spec:to_spec ~_force:force with
  | Ok j -> print_json j; 0
  | Error e -> fail "clone_error" e
let cell_to_arg = Arg.(value & opt (some string) None & info [ "to" ] ~docv:"SPEC")
let cell_clone_t = Term.(const cell_clone $ root_arg_cell $ cell_id_arg $ cell_to_arg $ cell_force_arg)


let cell_reprovision root cid =
  match Cell_reprovision_service.run ~root ~cell_id:cid with
  | Ok (init_j, j) -> print_json init_j; print_json j; 0
  | Error e -> fail "reprovision_error" e
let cell_reprovision_t = Term.(const cell_reprovision $ root_arg_cell $ cell_id_arg)


let cell_bridge root action socket timeout once gap_timeout cell key =
  match action with
  | "status" -> print_json (Cell_bridge_service.status ~root); 0
  | "start" -> (match cell with Some cid -> (match Cell_bridge_start_service.run ~root ~cell_id:cid with Ok j -> print_json j; 0 | Error e -> fail "bridge_error" e) | None -> fail "bridge_error" "cell id required")
  | "listen" -> print_json (Cell_bridge_listener_service.run ~root ~socket ~timeout ~once ~gap_timeout ?cell ?key ()); 0
  | "drain" -> print_json (Cell_bridge_listener_service.run ~root ~socket ~timeout ~once:false ~drain:true ~gap_timeout ?cell ?key ()); 0
  | _ -> fail "bridge_error" ("unknown bridge action: " ^ action)
let cell_bridge_action_arg = Arg.(required & pos 0 (some string) None & info [] ~docv:"ACTION")
let cell_bridge_socket_arg = Arg.(value & opt (some string) None & info [ "bridge-socket" ] ~docv:"PATH")
let cell_bridge_timeout_arg = Arg.(value & opt float 0.0 & info [ "timeout" ] ~docv:"SECONDS")
let cell_bridge_once_arg = Arg.(value & flag & info [ "once" ] ~doc:"Receive one envelope")
let cell_bridge_gap_arg = Arg.(value & opt float 0.0 & info [ "gap-timeout" ] ~docv:"SECONDS")
let cell_bridge_cell_arg = Arg.(value & opt (some string) None & info [ "cell" ] ~docv:"CELL")
let cell_bridge_key_arg = Arg.(value & opt (some string) None & info [ "bridge-key" ] ~docv:"KEY")
let cell_bridge_t = Term.(const cell_bridge $ root_arg_cell $ cell_bridge_action_arg $ cell_bridge_socket_arg $ cell_bridge_timeout_arg $ cell_bridge_once_arg $ cell_bridge_gap_arg $ cell_bridge_cell_arg $ cell_bridge_key_arg)



let cell_cmd =
  let doc = "Inspect agentctl cells using the pure OCaml state layer." in
  let info = Cmd.info "cell" ~version ~doc in
  Cmd.group info
    [ Cmd.v (Cmd.info "init-spec" ~doc:"Write the default cell.toml template.") cell_init_spec_t;
      Cmd.v (Cmd.info "list" ~doc:"List cells.") cell_list_t;
      Cmd.v (Cmd.info "show" ~doc:"Show a cell record.") cell_show_t;
      Cmd.v (Cmd.info "audit" ~doc:"Verify a cell's audit chains.") cell_audit_t;
      Cmd.v (Cmd.info "mirror" ~doc:"Show mirror status.") cell_mirror_t;
      Cmd.v (Cmd.info "quota" ~doc:"Show quota state.") cell_quota_t;
      Cmd.v (Cmd.info "quota-proxy" ~doc:"Start the cell quota proxy.") cell_quota_proxy_t;
      Cmd.v (Cmd.info "quota-stop" ~doc:"Stop the cell quota proxy.") cell_quota_stop_t;
      Cmd.v (Cmd.info "quota-reset" ~doc:"Reset the cell quota ledger.") cell_quota_reset_t;
      Cmd.v (Cmd.info "create" ~doc:"Create a cell state root.") cell_create_t;
      Cmd.v (Cmd.info "start" ~doc:"Start cell services.") cell_start_t;
      Cmd.v (Cmd.info "stop" ~doc:"Stop cell services.") cell_stop_t;
      Cmd.v (Cmd.info "status" ~doc:"Show state-derived cell status.") cell_status_t;
      Cmd.v (Cmd.info "gc" ~doc:"Find expired cells.") cell_gc_t;
      Cmd.v (Cmd.info "destroy" ~doc:"Destroy a cell state root.") cell_destroy_t;
      Cmd.v (Cmd.info "exec" ~doc:"Run a one-shot command in a cell.") cell_exec_t;
      Cmd.v (Cmd.info "snapshot" ~doc:"Create a cell snapshot.") cell_snapshot_t;
      Cmd.v (Cmd.info "clone" ~doc:"Clone a stopped cell.") cell_clone_t;
      Cmd.v (Cmd.info "reprovision" ~doc:"Reprovision a cell profile.") cell_reprovision_t;
      Cmd.v (Cmd.info "bridge" ~doc:"Run cell bridge actions.") cell_bridge_t;
      Cmd.v (Cmd.info "evidence" ~doc:"Collect cell evidence.") cell_evidence_t;
      Cmd.v (Cmd.info "provision" ~doc:"Run cell provisioning checks/actions.") cell_provision_t;
      Cmd.v (Cmd.info "doctor" ~doc:"Run cell runtime doctor checks.") cell_doctor_t;
      Cmd.v (Cmd.info "bootstrap" ~doc:"Run cell bootstrap orchestration.") cell_bootstrap_t;
      Cmd.v (Cmd.info "fleet" ~doc:"Show fleet status.") cell_fleet_t;
      cell_comms_cmd;
      cell_dsh_cmd ]


let host_list root = print_json (Host_commands.host_list ~root); 0
let host_show root hid =
  match Host_commands.host_show ~root ~host_id:hid with Ok j -> print_json j; 0 | Error e -> fail "no_such_host" e
let host_create root hid force display_base port_base network_policy service_account stage_dir =
  let stage_dir =
    if stage_dir <> "" then stage_dir
    else match Sys.getenv_opt "AGENTCTL_STAGE_DIR" with Some v when String.trim v <> "" -> String.trim v | _ -> "/var/lib/agentctl-service"
  in
  match Host_commands.host_create ~root ~host_id:hid ~force ~display_base ~port_base ~network_policy ~service_account ~stage_dir with
  | Ok j ->
      Printf.eprintf "[agentctl] created nested host %s root=%s display-base=%d port-base=%d%s\n%!" hid
        (Filename.concat (Filename.concat root "hosts") hid) display_base port_base
        (match service_account with Some a when a <> "" -> " account=" ^ a | _ -> "");
      print_json j; 0
  | Error e -> fail "host_error" e

let host_id_arg = Arg.(required & pos 0 (some string) None & info [] ~docv:"HOST_ID")
let force_arg = Arg.(value & flag & info [ "force" ] ~doc:"Replace an existing host")
let display_base_arg = Arg.(value & opt int 200 & info [ "display-base" ] ~docv:"N")
let port_base_arg = Arg.(value & opt int 20000 & info [ "port-base" ] ~docv:"N")
let policy_arg = Arg.(value & opt string "isolated" & info [ "network-policy" ] ~docv:"POLICY")
let host_list_t = Term.(const host_list $ root_arg_cell)
let host_show_t = Term.(const host_show $ root_arg_cell $ host_id_arg)
let host_service_account_arg = Arg.(value & opt (some string) None & info [ "service-account" ] ~docv:"ACCOUNT")
let host_stage_dir_arg = Arg.(value & opt string "" & info [ "stage-dir" ] ~docv:"DIR")
let host_create_t = Term.(const host_create $ root_arg_cell $ host_id_arg $ force_arg $ display_base_arg $ port_base_arg $ policy_arg $ host_service_account_arg $ host_stage_dir_arg)

let host_cmd =
  let doc = "Manage nested hosts using the pure OCaml state layer." in
  let info = Cmd.info "host" ~version ~doc in
  Cmd.group info [ Cmd.v (Cmd.info "list" ~doc:"List hosts.") host_list_t; Cmd.v (Cmd.info "show" ~doc:"Show a host.") host_show_t; Cmd.v (Cmd.info "create" ~doc:"Create a host.") host_create_t ]


let session_runtime root = Filename.concat root "runtime"
let session_list root =
  let rt = session_runtime root in
  State_store.all_sessions rt
  |> List.iter (fun (sid, data) ->
         let display = Json_util.int_default "display" data 0 in
         let cdp = Json_util.int_default "cdp_port" data 0 in
         let status = Json_util.string_default "status" data "" in
         let alive =
           match Json_util.member "pids" data with
           | Some (`Assoc f) ->
               f |> List.filter_map (fun (k, v) -> match v with `Int pid -> Some (k, Exec.pid_alive pid) | _ -> None)
               |> List.map (fun (k, a) -> Printf.sprintf "%S: %b" k a) |> String.concat ", "
           | _ -> ""
         in
         Printf.printf "%s\tstatus=%s\tdisplay=:%d\tcdp=%d\tprocs={%s}\n" sid status display cdp alive);
  0
let session_create root display cdp http network service_account fail_closed sandbox fs_grants device_grants environment sandbox_config force =
  match Session_create_service.create ~root ~display ~cdp_port:cdp ~http_port:http ~network_mode:network ~fail_closed ~sandbox ~fs_grants ~device_grants ~service_account ~force ~environment ~sandbox_config () with
  | Ok j ->
      Printf.eprintf "[agentctl] created session session-%d (display :%d, cdp 127.0.0.1:%d, http 127.0.0.1:%d%s)\n" display display cdp http
        (match service_account with Some a when a <> "" -> ", service account " ^ a | _ -> "");
      flush stderr;
      ignore j;
      0
  | Error e -> fail "session_error" e
let session_cua root sid = print_json (Session_cua_service.run ~root ~sid); 0
let session_start root sid =
  let j = Session_start_service.run ~root ~sid in
  if Json_util.bool_default "ok" j false then (Printf.eprintf "[agentctl] session %s running\n" sid; flush stderr; 0)
  else (print_json j; 1)
let session_status root sid = match Session_status.status_view ~runtime:(session_runtime root) ~sid with Ok j -> print_json j; 0 | Error e -> fail "no_such_session" e
let session_stop root sid =
  let j = Session_stop_service.run ~root ~sid in
  let foreign = match Json_util.member "foreign" j with Some (`List l) -> List.filter_map (function `String s -> Some s | _ -> None) l | _ -> [] in
  if foreign <> [] then (
    Printf.eprintf "[agentctl] session %s: could not signal %s (owned by another UID; use the service-account controller/root)\n" sid (String.concat ", " foreign);
    flush stderr;
    1)
  else if Json_util.bool_default "ok" j false then (Printf.eprintf "[agentctl] session %s stopped\n" sid; flush stderr; 0)
  else (print_json j; 1)
let session_destroy root sid =
  let existed = Sys.file_exists (State_store.session_state_path (session_runtime root) sid) in
  let j = Session_destroy_service.run ~root ~sid in
  if existed then (Printf.eprintf "[agentctl] session %s stopped\n" sid; flush stderr);
  if Json_util.bool_default "ok" j false then (Printf.eprintf "[agentctl] session %s destroyed\n" sid; flush stderr; 0)
  else (print_json j; 1)

let session_id_arg = Arg.(required & pos 0 (some string) None & info [] ~docv:"SESSION_ID")
let session_id_opt_arg = Arg.(value & pos 0 (some string) None & info [] ~docv:"SESSION_ID")
let resolve_session root sid =
  match sid with
  | Some s -> s
  | None -> (
      match Session_store.newest_session_id (session_runtime root) with
      | Some s -> s
      | None -> fail "no_such_session" "agentctl: no session exists; run `agentctl create` first")
let session_start_opt root sid = session_start root (resolve_session root sid)
let session_status_opt root sid = session_status root (resolve_session root sid)
let session_stop_opt root sid = session_stop root (resolve_session root sid)
let session_destroy_opt root sid = session_destroy root (resolve_session root sid)
let display_arg = Arg.(value & opt int 98 & info [ "display" ] ~docv:"N")
let cdp_arg = Arg.(value & opt int 9225 & info [ "cdp-port" ] ~docv:"N")
let http_arg = Arg.(value & opt int 18765 & info [ "http-port" ] ~docv:"N")
let network_arg = Arg.(value & opt string "isolated" & info [ "network" ] ~docv:"MODE")
let service_account_arg = Arg.(value & opt (some string) None & info [ "service-account" ] ~docv:"ACCOUNT")
let fail_closed_arg = Arg.(value & flag & info [ "fail-closed" ] ~doc:"Refuse standard CUA fallback")
let sandbox_arg = Arg.(value & flag & info [ "sandbox" ] ~doc:"Enable bubblewrap sandbox")
let fs_grant_arg = Arg.(value & opt_all string [] & info [ "fs-grant" ] ~docv:"MODE:/ABS")
let device_grant_arg = Arg.(value & opt_all string [] & info [ "device-grant" ] ~docv:"/ABS")
let env_arg = Arg.(value & opt_all string [] & info [ "env" ] ~docv:"KEY=VALUE")
let force_arg = Arg.(value & flag & info [ "force" ] ~doc:"Replace an existing session")
let sandbox_config_arg = Arg.(value & opt (some string) None & info [ "sandbox-config" ] ~docv:"FILE")
let session_start_t = Term.(const session_start_opt $ root_arg_cell $ session_id_opt_arg)
let session_cua_t = Term.(const session_cua $ root_arg_cell $ session_id_arg)
let session_list_t = Term.(const session_list $ root_arg_cell)
let session_create_t = Term.(const session_create $ root_arg_cell $ display_arg $ cdp_arg $ http_arg $ network_arg $ service_account_arg $ fail_closed_arg $ sandbox_arg $ fs_grant_arg $ device_grant_arg $ env_arg $ sandbox_config_arg $ force_arg)
let session_status_t = Term.(const session_status_opt $ root_arg_cell $ session_id_opt_arg)
let session_stop_t = Term.(const session_stop_opt $ root_arg_cell $ session_id_opt_arg)
let session_destroy_t = Term.(const session_destroy_opt $ root_arg_cell $ session_id_opt_arg)

let session_cmd =
  let doc = "Manage desktop sessions using the pure OCaml state layer." in
  let info = Cmd.info "session" ~version ~doc in
  Cmd.group info [ Cmd.v (Cmd.info "list" ~doc:"List sessions.") session_list_t; Cmd.v (Cmd.info "create" ~doc:"Create a session.") session_create_t; Cmd.v (Cmd.info "start" ~doc:"Start a session.") session_start_t; Cmd.v (Cmd.info "cua" ~doc:"Start the session CUA runtime.") session_cua_t; Cmd.v (Cmd.info "status" ~doc:"Show session status.") session_status_t; Cmd.v (Cmd.info "stop" ~doc:"Stop a session.") session_stop_t; Cmd.v (Cmd.info "destroy" ~doc:"Destroy a session.") session_destroy_t ]


let approval_runtime root = Filename.concat root "runtime"
let approval_list root = print_json (Approval_commands.list_pending ~runtime:(approval_runtime root) ~now:(Unix.gettimeofday ())); 0
let approval_expire root =
  let n = Approval_commands.expire_stale ~runtime:(approval_runtime root) ~now:(Unix.gettimeofday ()) in
  print_json (`Assoc [ ("ok", `Bool true); ("expired", `Int n) ]); 0
let approval_show root id =
  match Approval_commands.state_view ~runtime:(approval_runtime root) ~id with Ok j -> print_json j; 0 | Error e -> fail "approval_error" e

let approval_id_arg = Arg.(required & pos 0 (some string) None & info [] ~docv:"APPROVAL_ID")
let approval_list_t = Term.(const approval_list $ root_arg_cell)
let approval_expire_t = Term.(const approval_expire $ root_arg_cell)
let approval_show_t = Term.(const approval_show $ root_arg_cell $ approval_id_arg)

let approval_cmd =
  let doc = "Inspect approval state using the pure OCaml state layer." in
  let info = Cmd.info "approval" ~version ~doc in
  Cmd.group info [ Cmd.v (Cmd.info "list" ~doc:"List pending approvals.") approval_list_t; Cmd.v (Cmd.info "expire" ~doc:"Expire stale approvals.") approval_expire_t; Cmd.v (Cmd.info "show" ~doc:"Show an approval.") approval_show_t ]

let session_evidence root sid out =
  let j = Session_evidence_service.run ~root ~sid ~out_opt:out in
  print_json j;
  if Json_util.bool_default "ok" j false then 0 else 1
let session_out_arg = Arg.(value & opt (some string) None & info [ "out" ] ~docv:"DIR")
let session_evidence_opt root sid out =
  let sid = resolve_session root sid in
  session_evidence root sid out
let session_evidence_t = Term.(const session_evidence_opt $ root_arg_cell $ session_id_opt_arg $ session_out_arg)
let session_evidence_cmd_v = Cmd.v (Cmd.info "evidence" ~doc:"Collect session evidence.") session_evidence_t

let doctor_cmd root =
  let j = Doctor_service.run ~root in
  print_json j;
  if Json_util.bool_default "ok" j false then 0 else 1

let identity_cmd root session = print_json (Identity_service.run ~root ~session); 0
let session_opt_arg = Arg.(value & opt (some string) None & info [ "session" ] ~docv:"SESSION")
let doctor_t = Term.(const doctor_cmd $ root_arg_cell)
let identity_t = Term.(const identity_cmd $ root_arg_cell $ session_opt_arg)
let doctor_cmd_v = Cmd.v (Cmd.info "doctor" ~doc:"Run top-level agentctl doctor checks.") doctor_t
let identity_cmd_v = Cmd.v (Cmd.info "identity" ~doc:"Show resolved controller identity.") identity_t


let approve_request root action detail ttl agent session =
  let r = Approval_cli_service.request ~root ~action ~detail ~ttl ~agent ~session in
  print_json r;
  if Json_util.bool_default "ok" r false then 0 else 1
let approve_list root =
  let r = Approval_cli_service.list ~root in
  print_json r;
  if Json_util.bool_default "ok" r false then 0 else 1
let approve_answer root nonce yes =
  let r = Approval_cli_service.answer ~root ~nonce ~yes in
  print_json r;
  if Json_util.bool_default "ok" r false then 0 else 1

let approve_action_arg = Arg.(required & pos 0 (some string) None & info [] ~docv:"ACTION")
let approve_detail_arg = Arg.(value & opt string "" & info [ "detail" ] ~docv:"DETAIL")
let approve_ttl_arg = Arg.(value & opt int 600 & info [ "ttl" ] ~docv:"SECONDS")
let approve_agent_arg = Arg.(value & opt string "agent" & info [ "agent" ] ~docv:"NAME")
let approve_session_arg = Arg.(value & opt (some string) None & info [ "session" ] ~docv:"SESSION")
let approve_nonce_arg = Arg.(required & pos 0 (some string) None & info [] ~docv:"NONCE")
let approve_yes_arg = Arg.(value & flag & info [ "yes" ] ~doc:"Approve instead of deny")
let approve_no_arg = Arg.(value & flag & info [ "no" ] ~doc:"Deny")
let approve_answer root nonce yes no = approve_answer root nonce (yes && not no)
let approve_request_t = Term.(const approve_request $ root_arg_cell $ approve_action_arg $ approve_detail_arg $ approve_ttl_arg $ approve_agent_arg $ approve_session_arg)
let approve_list_t = Term.(const approve_list $ root_arg_cell)
let approve_answer_t = Term.(const approve_answer $ root_arg_cell $ approve_nonce_arg $ approve_yes_arg $ approve_no_arg)

let approve_ui root display no_gui timeout =
  let r = Approval_ui_cli_service.run ~root ~display ~no_gui ~timeout in
  print_json r;
  if Json_util.bool_default "ok" r false then 0 else 1
let approve_display_arg = Arg.(value & opt string ":0" & info [ "display" ] ~docv:"DISPLAY")
let approve_no_gui_arg = Arg.(value & flag & info [ "no-gui" ] ~doc:"Disable zenity prompts")
let approve_timeout_arg = Arg.(value & opt float 0.0 & info [ "timeout" ] ~docv:"SECONDS")
let approve_ui_t = Term.(const approve_ui $ root_arg_cell $ approve_display_arg $ approve_no_gui_arg $ approve_timeout_arg)

let approve_cmd_v = Cmd.group (Cmd.info "approve" ~version ~doc:"Approval broker commands.") [ Cmd.v (Cmd.info "request" ~doc:"Request approval.") approve_request_t; Cmd.v (Cmd.info "list" ~doc:"List pending approvals.") approve_list_t; Cmd.v (Cmd.info "answer" ~doc:"Answer an approval request.") approve_answer_t; Cmd.v (Cmd.info "ui" ~doc:"Run approval controller UI.") approve_ui_t ]


let toolchain_show root flake out_link =
  let flake = Option.value ~default:(Filename.concat root "flake.nix") flake in
  let out_link = Option.value ~default:"/var/lib/agentctl-service/current" out_link in
  print_json (Toolchain_service.show ~flake ~out_link); 0
let toolchain_build root flake out_link =
  let flake = Option.value ~default:(Filename.concat root "flake.nix") flake in
  let out_link = Option.value ~default:"/var/lib/agentctl-service/current" out_link in
  match Toolchain_service.build ~flake ~out_link with
  | Ok j -> print_json j; 0
  | Error e -> prerr_endline e; if String.starts_with ~prefix:"NEEDS_ROOT" e then 3 else 1
let toolchain_flake_arg = Arg.(value & opt (some string) None & info [ "flake" ] ~docv:"FILE")
let toolchain_out_arg = Arg.(value & opt (some string) None & info [ "out-link" ] ~docv:"PATH")
let toolchain_show_t = Term.(const toolchain_show $ root_arg_cell $ toolchain_flake_arg $ toolchain_out_arg)
let toolchain_build_t = Term.(const toolchain_build $ root_arg_cell $ toolchain_flake_arg $ toolchain_out_arg)
let toolchain_cmd = Cmd.group (Cmd.info "toolchain" ~version ~doc:"Inspect or build the flake toolchain.") [ Cmd.v (Cmd.info "show" ~doc:"Show toolchain state.") toolchain_show_t; Cmd.v (Cmd.info "build" ~doc:"Build the flake toolchain.") toolchain_build_t ]


let service_account_check _root account_opt account_pos =
  let account =
    match account_opt with
    | Some a when a <> "" -> a
    | _ ->
        (match account_pos with
         | Some a when a <> "" -> a
         | _ -> (match Sys.getenv_opt "AGENT_SERVICE_ACCOUNT" with Some a when a <> "" -> a | _ -> "agentctl"))
  in
  match Service_account_check_service.check ~account ~stage_dir:"/var/lib/agentctl-service" with
  | Ok j -> print_json j; 0
  | Error (needs_root, e) -> prerr_endline e; if needs_root then 3 else 1
let service_account_arg = Arg.(value & pos 0 (some string) None & info [] ~docv:"ACCOUNT")
let service_account_opt_arg = Arg.(value & opt (some string) None & info [ "account" ] ~docv:"ACCOUNT")
let service_account_check_root_arg = Arg.(value & opt string "" & info [ "root" ] ~docv:"DIR" ~doc:"Controller state root")
let service_account_check_t = Term.(const service_account_check $ service_account_check_root_arg $ service_account_opt_arg $ service_account_arg)
let service_account_check_cmd = Cmd.v (Cmd.info "service-account-check" ~doc:"Check a service account.") service_account_check_t


let session_exec root sid cmd timeout =
  match Session_exec_service.run ~root ~sid ~cmd ~timeout with
  | Ok j -> print_json j; if Json_util.bool_default "ok" j false then 0 else 1
  | Error e -> fail "session_error" e
let session_exec_timeout_arg = Arg.(value & opt float 30.0 & info [ "timeout" ] ~docv:"SECONDS")
let session_exec_t = Term.(const session_exec $ root_arg_cell $ session_id_arg $ exec_cmd_arg $ session_exec_timeout_arg)
let session_exec_cmd = Cmd.v (Cmd.info "exec" ~doc:"Run a command in a session.") session_exec_t


let audit_verify root session all central =
  match Audit_cli_service.verify ~root ~session ~all ~central with
  | Error e -> fail "audit_error" e
  | Ok r -> print_json r; if Json_util.bool_default "ok" r false then 0 else 1
let audit_tail root session central agent n =
  match Audit_cli_service.tail ~root ~session ~central ~agent ~n with
  | Error e -> fail "audit_error" e
  | Ok lines -> List.iter print_endline lines; 0
let audit_session_arg = Arg.(value & opt (some string) None & info [ "session" ] ~docv:"SESSION")
let audit_all_arg = Arg.(value & flag & info [ "all" ] ~doc:"Verify all sessions")
let audit_central_arg = Arg.(value & flag & info [ "central" ] ~doc:"Use host audit")
let audit_agent_arg = Arg.(value & opt (some string) None & info [ "agent" ] ~docv:"ACTOR")
let audit_n_arg = Arg.(value & opt int 20 & info [ "n" ] ~docv:"N")
let audit_verify_t = Term.(const audit_verify $ root_arg_cell $ audit_session_arg $ audit_all_arg $ audit_central_arg)
let audit_tail_t = Term.(const audit_tail $ root_arg_cell $ audit_session_arg $ audit_central_arg $ audit_agent_arg $ audit_n_arg)
let audit_append root event actor fields_json =
  let fields =
    if String.trim fields_json = "" then []
    else
      match Yojson.Safe.from_string fields_json with
      | `Assoc f -> f
      | _ -> []
  in
  let runtime = Paths.runtime_of_root root in
  let path = Host_audit.audit_path runtime in
  let rec_ =
    `Assoc
      (("ts", `String (Json_util.now_iso ()))
      :: ("event", `String event)
      :: ("action", `String event)
      :: ("actor", `String (if actor = "" then "controller" else actor))
      :: fields)
  in
  let appended = Audit_store.append ~genesis:Audit.genesis_hash path rec_ in
  print_json appended;
  0
let audit_event_arg = Arg.(required & opt (some string) None & info [ "event" ] ~docv:"EVENT")
let audit_actor_arg = Arg.(value & opt string "" & info [ "actor" ] ~docv:"ACTOR")
let audit_fields_arg = Arg.(value & opt string "" & info [ "fields" ] ~docv:"JSON")
let audit_append_t = Term.(const audit_append $ root_arg_cell $ audit_event_arg $ audit_actor_arg $ audit_fields_arg)
let audit_cmd = Cmd.group (Cmd.info "audit" ~version ~doc:"Verify, tail or append audit logs.") [ Cmd.v (Cmd.info "verify" ~doc:"Verify audit chains.") audit_verify_t; Cmd.v (Cmd.info "tail" ~doc:"Tail audit records.") audit_tail_t; Cmd.v (Cmd.info "append" ~doc:"Append a host audit event.") audit_append_t ]


let task_run root sid interval max_ticks =
  match Session_task_service.run ~root ~sid with
  | Error e -> fail "session_error" e
  | Ok _ -> let j = Session_task_service.watch ~root ~sid ~interval ~max_ticks in print_json j; if Json_util.bool_default "ok" j false then 0 else 1
let task_interval_arg = Arg.(value & opt float 1.0 & info [ "interval" ] ~docv:"SECONDS")
let task_max_ticks_arg = Arg.(value & opt int (-1) & info [ "max-ticks" ] ~docv:"N")
let task_cmd = Cmd.v (Cmd.info "task" ~doc:"Run a session as a task.") Term.(const task_run $ root_arg_cell $ session_id_arg $ task_interval_arg $ task_max_ticks_arg)


let cua_call root session tool args_json screenshot_out timeout =
  match Session_cua_call_service.run ~root ~sid:session ~tool ~args_json ~screenshot_out ~timeout with
  | Error e -> fail "cua_error" e
  | Ok j -> print_json j; Session_cua_call_service.exit_code j
let cua_session_arg = Arg.(value & opt string "" & info [ "session" ] ~docv:"SESSION")
let cua_tool_arg = Arg.(required & opt (some string) None & info [ "tool" ] ~docv:"TOOL")
let cua_args_arg = Arg.(value & opt string "{}" & info [ "args-json" ] ~docv:"JSON")
let cua_shot_arg = Arg.(value & opt (some string) None & info [ "screenshot-out" ] ~docv:"PATH")
let cua_timeout_arg = Arg.(value & opt float 90.0 & info [ "timeout" ] ~docv:"SECONDS")
let cua_call_t = Term.(const cua_call $ root_arg_cell $ cua_session_arg $ cua_tool_arg $ cua_args_arg $ cua_shot_arg $ cua_timeout_arg)
let cua_call_cmd = Cmd.v (Cmd.info "cua" ~doc:"Call an allowlisted CUA tool on a session.") cua_call_t


let demo_run root session out =
  match Session_demo_service.run ~root ~session ~out with
  | Ok j -> print_json j; if Json_util.bool_default "ok" j false then 0 else 1
  | Error e -> fail "demo_error" e
let demo_session_arg = Arg.(required & opt (some string) None & info [ "session" ] ~docv:"SESSION")
let demo_out_arg = Arg.(value & opt (some string) None & info [ "out" ] ~docv:"DIR")
let demo_t = Term.(const demo_run $ root_arg_cell $ demo_session_arg $ demo_out_arg)
let demo_cmd = Cmd.v (Cmd.info "demo" ~doc:"Run the session evidence demo.") demo_t

let record_run root session duration fps size preset crf threads no_cursor out =
  let j =
    Session_record_service.run ~root ~session ~duration ~fps ~size ~preset ~crf ~threads
      ~draw_mouse:(not no_cursor) ~out ()
  in
  print_json j;
  if Json_util.bool_default "ok" j false then 0 else 1
let record_session_arg = Arg.(value & opt string "" & info [ "session" ] ~docv:"SESSION" ~doc:"Session id (default newest session).")
let record_duration_arg = Arg.(value & opt float 10.0 & info [ "duration" ] ~docv:"SECONDS" ~doc:"Recording length in seconds (0.5..3600).")
let record_fps_arg = Arg.(value & opt int 30 & info [ "fps" ] ~docv:"N" ~doc:"Capture framerate (1..120).")
let record_size_arg = Arg.(value & opt string "" & info [ "size" ] ~docv:"WxH" ~doc:"Video size WxH (default session screen).")
let record_preset_arg = Arg.(value & opt string "veryfast" & info [ "preset" ] ~docv:"PRESET" ~doc:"libx264 preset (default veryfast).")
let record_crf_arg = Arg.(value & opt int 23 & info [ "crf" ] ~docv:"N" ~doc:"libx264 CRF 0..51 (default 23).")
let record_threads_arg = Arg.(value & opt int 2 & info [ "threads" ] ~docv:"N" ~doc:"x264 threads (default 2).")
let record_no_cursor_arg = Arg.(value & flag & info [ "no-cursor" ] ~doc:"Do not draw mouse cursor.")
let record_t =
  Term.(const record_run $ root_arg_cell $ record_session_arg $ record_duration_arg $ record_fps_arg
        $ record_size_arg $ record_preset_arg $ record_crf_arg $ record_threads_arg
        $ record_no_cursor_arg $ demo_out_arg)
let record_cmd = Cmd.v (Cmd.info "record" ~doc:"Record a bounded MP4 video of a session's X display.") record_t

(* ---- Agent System DSL commands ------------------------------------- *)

let dsl_print_errors errs =
  List.iter
    (fun e ->
      match e with
      | `Assoc f ->
          let g k = match List.assoc_opt k f with Some (`String x) -> x | _ -> "" in
          let path = g "path" in
          Printf.eprintf "%s%s (%s)\n" (if path = "" then "" else path ^ ": ") (g "message") (g "code")
      | _ -> ())
    errs

let dsl_validate_cmd manifest json =
  match Dsl_service.cmd_validate manifest with
  | ok, errs, _ ->
      if json then print_json (`Assoc [ ("ok", `Bool ok); ("errors", `List errs) ])
      else if ok then print_endline ("ok: " ^ manifest)
      else dsl_print_errors errs;
      if ok then 0 else 1

let dsl_inspect_cmd manifest json =
  match Dsl_service.cmd_inspect manifest with
  | ok, errs, model -> (
      (if json then (
         match model with
         | Some m -> print_json (`Assoc [ ("ok", `Bool true); ("model", m) ])
         | None -> print_json (`Assoc [ ("ok", `Bool false); ("errors", `List errs) ]))
       else
         match model with
         | Some m -> print_json m
         | None -> dsl_print_errors errs);
      if ok then 0 else 1)

let dsl_install_bundle dir profile dsh_bin json =
  if profile = "" then (
    if json then print_json (`Assoc [ ("ok", `Bool false); ("errors", `List [ `Assoc [ ("code", `String "E_USAGE"); ("path", `String ""); ("message", `String "install requires --profile <name> (or DSH_PROFILE)") ] ]) ])
    else Printf.eprintf "install requires --profile <name> (or DSH_PROFILE in the environment)\n";
    2)
  else if not (Sys.file_exists (Filename.concat dir "package.json")) then (
    if json then print_json (`Assoc [ ("ok", `Bool false); ("errors", `List [ `Assoc [ ("code", `String "E_IO"); ("path", `String dir); ("message", `String "not a built bundle (missing package.json); run build first") ] ]) ])
    else Printf.eprintf "%s: not a built bundle (missing package.json); run build first\n" dir;
    2)
  else
    let cmd = Printf.sprintf "%s plugin --profile %s add %s" (Filename.quote dsh_bin) (Filename.quote profile) (Filename.quote dir) in
    let st = Sys.command cmd in
    if st = 0 then (
      if json then print_json (`Assoc [ ("ok", `Bool true); ("install", `Assoc [ ("profile", `String profile); ("status", `Int 0) ]) ])
      else Printf.printf "installed %s into profile %s\n" dir profile;
      0)
    else (
      if json then print_json (`Assoc [ ("ok", `Bool false); ("install", `Assoc [ ("profile", `String profile); ("status", `Int st) ]) ])
      else Printf.eprintf "install failed (%d): %s\n" st cmd;
      if st = 0 then 2 else st)

let dsl_build_cmd manifest out json check install profile dsh_bin =
  match Dsl_service.compile_file manifest with
  | Error errs ->
      if json then print_json (`Assoc [ ("ok", `Bool false); ("errors", `List errs) ]) else dsl_print_errors errs;
      1
  | Ok files ->
      let entries = Dsl_service.files_of files in
      if check then (
        let drift =
          List.filter_map
            (fun (name, content) ->
              let target = Filename.concat out name in
              match (try Some (In_channel.with_open_bin target In_channel.input_all) with Sys_error _ -> None) with
              | Some existing when existing = content -> None
              | _ -> Some name)
            entries
        in
        if json then print_json (`Assoc [ ("ok", `Bool (drift = [])); ("drift", `List (List.map (fun d -> `String d) drift)); ("outDir", `String out) ])
        else if drift = [] then print_endline ("up to date: " ^ out)
        else List.iter (fun n -> Printf.eprintf "%s is out of date\n" (Filename.concat out n)) drift;
        if drift = [] then 0 else 1)
      else (
        match Dsl_service.write_bundle entries out with
        | Error e ->
            if json then print_json (`Assoc [ ("ok", `Bool false); ("errors", `List [ e ]) ]) else dsl_print_errors [ e ];
            2
        | Ok () ->
            if install then dsl_install_bundle out profile dsh_bin json
            else (
              if json then print_json (`Assoc [ ("ok", `Bool true); ("out", `String out); ("files", `List (List.map (fun (k, _) -> `String k) entries)) ])
              else print_endline ("built " ^ string_of_int (List.length entries) ^ " files into " ^ out);
              0))

let dsl_install_cmd manifest out json profile dsh_bin =
  match Dsl_service.compile_file manifest with
  | Error errs ->
      if json then print_json (`Assoc [ ("ok", `Bool false); ("errors", `List errs) ]) else dsl_print_errors errs;
      1
  | Ok files ->
      (match Dsl_service.write_bundle (Dsl_service.files_of files) out with
       | Error e ->
           if json then print_json (`Assoc [ ("ok", `Bool false); ("errors", `List [ e ]) ]) else dsl_print_errors [ e ];
           2
       | Ok () -> dsl_install_bundle out profile dsh_bin json)

let dsl_check_cmd manifest dsh_bin profile json =
  match Dsl_service.check_bundle manifest ~dsh_bin ~profile with
  | Error errs ->
      if json then print_json (`Assoc [ ("ok", `Bool false); ("errors", `List errs) ]) else dsl_print_errors errs;
      1
  | Ok j ->
      print_json j;
      if Json_util.bool_default "ok" j false then 0 else 1

let manifest_arg = Arg.(required & pos 0 (some string) None & info [] ~docv:"MANIFEST")
let out_dir_arg = Arg.(value & opt string "dist" & info [ "o"; "out" ] ~docv:"DIR" ~doc:"Output bundle directory")
let dsl_bin_arg = Arg.(value & opt string "dsh" & info [ "dsh" ] ~docv:"BIN" ~doc:"DSH executable")
let default_dsl_profile () = match Sys.getenv_opt "DSH_PROFILE" with Some p when p <> "" -> p | _ -> "web"
let dsl_profile_arg = Arg.(value & opt string (default_dsl_profile ()) & info [ "profile" ] ~docv:"NAME" ~doc:"DSH profile name (default: $DSH_PROFILE or web)")
let json_flag_arg = Arg.(value & flag & info [ "json" ] ~doc:"Machine-readable JSON output")

let dsl_validate_t = Term.(const dsl_validate_cmd $ manifest_arg $ json_flag_arg)
let dsl_inspect_t = Term.(const dsl_inspect_cmd $ manifest_arg $ json_flag_arg)
let dsl_build_check_arg = Arg.(value & flag & info [ "check" ] ~doc:"Exit 0 if DIR is up to date, 1 if it would change")
let dsl_install_flag = Arg.(value & flag & info [ "install" ] ~doc:"Build, then install the bundle into a DSH profile")
let dsl_build_t = Term.(const dsl_build_cmd $ manifest_arg $ out_dir_arg $ json_flag_arg $ dsl_build_check_arg $ dsl_install_flag $ dsl_profile_arg $ dsl_bin_arg)
let dsl_install_t = Term.(const dsl_install_cmd $ manifest_arg $ out_dir_arg $ json_flag_arg $ dsl_profile_arg $ dsl_bin_arg)
let dsl_check_t = Term.(const dsl_check_cmd $ manifest_arg $ dsl_bin_arg $ dsl_profile_arg $ json_flag_arg)

let dsl_cmd =
  let info = Cmd.info "dsl" ~version ~doc:"Agent System DSL: validate, inspect, build and check team manifests." in
  Cmd.group info
    [
      Cmd.v (Cmd.info "validate" ~doc:"Validate a manifest.") dsl_validate_t;
      Cmd.v (Cmd.info "inspect" ~doc:"Print the normalized model.") dsl_inspect_t;
      Cmd.v (Cmd.info "build" ~doc:"Compile a manifest to a DSH bundle.") dsl_build_t;
      Cmd.v (Cmd.info "install" ~doc:"Build and install the bundle into a DSH profile.") dsl_install_t;
      Cmd.v (Cmd.info "check" ~doc:"Check a compiled bundle against a live DSH installation.") dsl_check_t;
    ]

(* ---- Agent registry commands ---------------------------------------- *)

let registry_path_arg = Arg.(value & opt string "registry/agents.json" & info [ "registry" ] ~docv:"FILE" ~doc:"Registry declaration (JSON)")
let registry_profile_arg = Arg.(value & opt string "web" & info [ "profile" ] ~docv:"NAME" ~doc:"DSH profile name")
let registry_dsh_arg = Arg.(value & opt (some string) None & info [ "dsh" ] ~docv:"BIN" ~doc:"DSH executable")

let registry_cell_arg = Arg.(value & opt (some string) None & info [ "cell" ] ~docv:"ID" ~doc:"Check against this cell's own comms and sessions")
let registry_root_arg = Arg.(value & opt string "" & info [ "root" ] ~docv:"DIR" ~doc:"Controller state root holding cells/ (with --cell)")

let registry_check_cmd registry profile dsh_bin cell root json =
  match Registry.run_check ~cell ~root ~registry_path:registry ~profile ~dsh_bin_opt:dsh_bin () with
  | Error errs ->
      print_json (`Assoc [ ("ok", `Bool false); ("errors", `List errs) ]);
      2
  | Ok (report, fails) ->
      if json then print_json report else print_string (Registry.render_table report);
      if fails > 0 then 1 else 0

let registry_plan_cmd registry profile dsh_bin json =
  match Registry.plan_actions ~registry_path:registry ~profile ~dsh_bin_opt:dsh_bin with
  | Error errs ->
      print_json (`Assoc [ ("ok", `Bool false); ("errors", `List errs) ]);
      2
  | Ok actions ->
      let j = `Assoc [ ("ok", `Bool true); ("actions", `List (List.map (fun a -> `Assoc [ ("kind", `String a.Registry.kind); ("target", `String a.Registry.target); ("detail", `String a.Registry.detail) ]) actions)) ] in
      if json then print_json j else print_string (Registry.render_plan actions);
      0

let registry_apply_cmd registry profile dsh_bin cell root json dry_run =
  match Registry.apply ~cell ~root ~registry_path:registry ~profile ~dsh_bin_opt:dsh_bin ~dry_run () with
  | Error errs ->
      print_json (`Assoc [ ("ok", `Bool false); ("errors", `List errs) ]);
      2
  | Ok j ->
      if json then print_json j else print_string (Registry.render_apply j);
      if Json_util.bool_default "ok" j true then 0 else 1

let registry_check_t = Term.(const registry_check_cmd $ registry_path_arg $ registry_profile_arg $ registry_dsh_arg $ registry_cell_arg $ registry_root_arg $ json_flag_arg)
let registry_plan_t = Term.(const registry_plan_cmd $ registry_path_arg $ registry_profile_arg $ registry_dsh_arg $ json_flag_arg)
let registry_apply_t = Term.(const registry_apply_cmd $ registry_path_arg $ registry_profile_arg $ registry_dsh_arg $ registry_cell_arg $ registry_root_arg $ json_flag_arg $ (Arg.(value & flag & info [ "dry-run" ] ~doc:"Show what apply would do without changing anything")))

let registry_cmd =
  let info = Cmd.info "registry" ~version ~doc:"Agent registry: declared intended state and a read/write reconciler." in
  Cmd.group info
    [
      Cmd.v (Cmd.info "check" ~doc:"Compare the declared registry with installed state (read-only).") registry_check_t;
      Cmd.v (Cmd.info "plan" ~doc:"List the changes apply would make.") registry_plan_t;
      Cmd.v (Cmd.info "apply" ~doc:"Create missing identities, wake paths and bundle installs.") registry_apply_t;
    ]

let api_worker root =
  let root = if root = "" then Sys.getcwd () else root in
  (try
     while true do
       let line = input_line stdin in
       if String.trim line <> "" then (
         let out = Api_worker.handle_line ~root line in
         print_endline (Yojson.Safe.to_string out);
         flush stdout)
     done
   with End_of_file -> ());
  0

let api_worker_root_arg = Arg.(value & opt string "" & info [ "root" ] ~docv:"DIR" ~doc:"State root (default: cwd).")
let api_worker_t = Term.(const api_worker $ api_worker_root_arg)
let api_worker_cmd = Cmd.v (Cmd.info "api-worker" ~doc:"Run the JSON-lines cell API worker.") api_worker_t

let session_alias_cmds =
  [
    Cmd.v (Cmd.info "create" ~doc:"Create a session directory.") session_create_t;
    Cmd.v (Cmd.info "start" ~doc:"Start session processes.") session_start_t;
    Cmd.v (Cmd.info "stop" ~doc:"Stop session processes.") session_stop_t;
    Cmd.v (Cmd.info "destroy" ~doc:"Destroy a session.") session_destroy_t;
    Cmd.v (Cmd.info "status" ~doc:"Show session status.") session_status_t;
    Cmd.v (Cmd.info "list" ~doc:"List sessions.") session_list_t;
  ]

let main_cmd = Cmd.group (Cmd.info "agentctl-ocaml" ~version ~doc:"OCaml agentctl compatibility CLI.") ([ doctor_cmd_v; identity_cmd_v; session_evidence_cmd_v; cell_cmd; host_cmd; session_cmd; approval_cmd; approve_cmd_v; toolchain_cmd; service_account_check_cmd; session_exec_cmd; audit_cmd; task_cmd; cua_call_cmd; demo_cmd; record_cmd; dsl_cmd; registry_cmd; api_worker_cmd ] @ session_alias_cmds)
let () =
  let argv = Sys.argv in
  let rest = Array.to_list argv |> List.tl in
  (* Global --runtime-dir (Python CLI parity): applies to all commands. *)
  let rec scan = function
    | [] -> ()
    | "--runtime-dir" :: v :: r -> Unix.putenv "AGENTCTL_RUNTIME" v; scan r
    | a :: r when String.starts_with ~prefix:"--runtime-dir=" a ->
        Unix.putenv "AGENTCTL_RUNTIME" (String.sub a 14 (String.length a - 14)); scan r
    | _ :: r -> scan r
  in
  scan rest;
  (* drop --runtime-dir and its value before cmdliner parsing *)
  let rec drop_vals acc = function
    | [] -> List.rev acc
    | a :: _ :: r when a = "--runtime-dir" -> drop_vals acc r
    | a :: r when String.starts_with ~prefix:"--runtime-dir=" a -> drop_vals acc r
    | a :: r -> drop_vals (a :: acc) r
  in
  let rest = drop_vals [] rest in
  let normalized = Cli_compat.normalize rest in
  (* Python raises SystemExit("agentctl cell: cell id required") (exit 1) when a
     cell action that needs an id gets none; cmdliner would exit 2. *)
  let cell_id_optional =
    match normalized with
    | "cell" :: "comms" :: "shared-vhost" :: _ -> true
    | "cell" :: "mirror" :: "listen" :: _ -> true
    | "cell" :: "bridge" :: ("status" | "listen" | "drain") :: _ -> true
    | "cell" :: ("gc" | "fleet" | "doctor" | "init-spec" | "create" | "list") :: _ -> true
    | _ -> false
  in
  (match normalized with
  | "cell" :: action :: tail
    when (not cell_id_optional)
         && List.mem action [ "show"; "status"; "destroy"; "comms"; "dsh"; "bootstrap"; "provision"; "audit"; "mirror"; "quota"; "evidence"; "start"; "stop"; "snapshot"; "clone"; "reprovision"; "exec" ]
         && not (List.exists (fun a -> String.starts_with ~prefix:"c-" a) tail) ->
      Printf.eprintf "agentctl cell: cell id required\n%!";
      exit 1
  | _ -> ());
  let argv' = Array.of_list (List.hd (Array.to_list argv) :: normalized) in
  let rc = Cmd.eval' ~argv:argv' main_cmd in
  (* argparse exits 2 on CLI usage errors; cmdliner uses 124 for cli_error. *)
  exit (if rc = 124 then 2 else rc)
