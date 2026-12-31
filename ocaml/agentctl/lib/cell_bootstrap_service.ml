(** P2 bootstrap orchestration service. *)

let port_of_cell cell name default =
  match Json_util.member "ports" cell with
  | Some (`Assoc f) -> (match List.assoc_opt name f with Some (`Int i) -> i | _ -> default)
  | _ -> default

let duration_seconds s =
  let s = String.trim s in
  if s = "" then 0.0
  else
    let n = String.length s in
    let unit = s.[n - 1] in
    let num = try float_of_string (String.sub s 0 (n - 1)) with _ -> (try float_of_string s with _ -> 0.0) in
    match unit with 's' -> num | 'm' -> num *. 60.0 | 'h' -> num *. 3600.0 | 'd' -> num *. 86400.0 | _ -> num

let msgboard_messages ~root ~cell_id ~channel ~limit =
  let c = match State_store.read_cell root cell_id with Ok c -> c | Error _ -> `Assoc [] in
  let iso = Cell_isolation_service.active ~cell:c in
  let port = if iso then 8080 else port_of_cell c "msgboard" 8080 in
  let token = match Msgboard_service.operator_token ~root ~cell_id with Some t -> t | None -> "" in
  let headers = [ Msgboard_http_contract.auth_header ~token ] in
  (try
     let response =
       if iso then
         match Cell_probe_service.http_get ~root ~cell_id ~port ~path:(Msgboard_http_contract.messages_path channel limit) ~timeout:3.0 ~token:(Some token) with
         | Ok j -> { Dsh_api.status = 200; body = Yojson.Safe.to_string j; headers = [] }
         | Error _ -> { Dsh_api.status = 0; body = ""; headers = [] }
       else Http_client.request ~host:"127.0.0.1" ~port ~method_:"GET" ~path:(Msgboard_http_contract.messages_path channel limit) ~headers ~body:None ~timeout:3.0
     in
     match response with
     | { Dsh_api.status = 200; body; _ } -> (
         try Msgboard_http_contract.messages_from_response ~data:(Yojson.Safe.from_string body) with _ -> [])
     | _ -> []
   with _ -> [])

let online_wait ~root ~cell_id ~timeout =
  let deadline = Unix.gettimeofday () +. timeout in
  let rec loop () =
    if List.exists (fun channel -> List.exists Bootstrap_tail_contract.is_online_message (msgboard_messages ~root ~cell_id ~channel ~limit:50)) Bootstrap_tail_contract.online_channels then true
    else if Unix.gettimeofday () >= deadline then false
    else (Unix.sleepf 2.0; loop ())
  in
  loop ()

let run ?(online_timeout = 60.0) ?(skip_online_wait = false) ~root ~cell_id ~only () =
  match State_store.read_cell root cell_id with
  | Error e -> Json_util.error "no_such_cell" e
  | Ok cell ->
      if Json_util.string_default "status" cell "" = "QUARANTINED" then Bootstrap_contract.quarantined_error
      else match Cell_start_access_service.precheck_verb ~verb:"bootstrap" ~cell_id ~cell with
      | Some err -> err
      | None ->
        let steps = Cell_bootstrap.selected_steps ~only in
        let ok_step step detail =
          ignore (Audit_store.append_cell root cell_id ~action:"cell.bootstrap_step" ~detail:(Bootstrap_contract.step_audit_record ~step ~detail));
          Ok ()
        in
        let fail step msg =
          ignore (Audit_store.append_cell root cell_id ~action:"cell.bootstrap_failed" ~detail:(Bootstrap_contract.failure_audit ~step ~error:msg));
          let c = match State_store.read_cell root cell_id with Ok c -> c | Error _ -> cell in
          State_store.write_cell root cell_id (Bootstrap_contract.failed_update ~cell:c);
          Error (Bootstrap_contract.failed_error ~step ~message:msg ~code:"bootstrap_failed")
        in
        let rec loop = function
          | [] -> Ok ()
          | step :: rest -> (
              match step with
              | "quota" -> (
                  match State_store.read_cell root cell_id with
                  | Error e -> fail "quota" e
                  | Ok c ->
                      let setup = Cell_quota_setup_service.setup ~root ~cell_id ~cell:c in
                      ignore (Cell_quota_service.rewrite_profile ~root ~cell_id ~cell:c);
                      let key_id = match Json_util.member "key_id" setup with Some (`String k) -> Some k | _ -> None in
                      ignore (ok_step "quota" (`Assoc [ ("key_id", match key_id with Some k -> `String k | None -> `Null) ]));
                      let q = Quota_proxy_service.start ~root ~cell_id ~cell:c in
                      if Json_util.bool_default "started" q false || Json_util.bool_default "already_running" q false then
                        (match ok_step "quota_proxy" (`Assoc [ ("port", `Int (Quota_proxy_service.quota_port ~cell:c)) ]) with Ok () -> loop rest | Error e -> Error e)
                      else fail "quota" (Json_util.string_default "error" q "quota proxy did not start"))
              | "comms" -> (
                  match State_store.read_cell root cell_id with
                  | Error e -> fail "comms" e
                  | Ok c -> (
                      let r = Comms_service.start ~root ~cell_id ~cell:c in
                      print_endline (Yojson.Safe.pretty_to_string r);
                      if Json_util.bool_default "ok" r false then (match ok_step "comms" (`Assoc []) with Ok () -> loop rest | Error e -> Error e)
                      else fail "comms" "comms_start failed"))
              | "dsh" -> (
                  match State_store.read_cell root cell_id with
                  | Error e -> fail "dsh" e
                  | Ok c ->
                      let profile = match Json_util.member "dsh" c with Some d -> Json_util.string_default "profile" d "cell" | None -> "cell" in
                      ignore (Dsh_profile_service.init ~root ~cell_id ~cell:c ());
                      ignore (ok_step "profile" (`Assoc []));
                      let p = if Cell_isolation_service.active ~cell:c then 30 + 3080 else port_of_cell c "dsh_web" 3080 in
                      let env = Cell_lifecycle_service.base_env ~root ~cell_id ~cell:c in
                      let bin = try Cell_lifecycle_service.dsh_binary () with _ -> "dsh" in
                      let ok = if Cell_isolation_service.active ~cell:c && Supervisor_service.supervisor_alive ~root cell_id then Supervisor_service.add ~root ~cell_id ~name:"dsh" ~cmd:[ bin; "--profile"; profile; "--port"; string_of_int p; "--no-open" ] ~env:(Some env) else (ignore (Host_executor.spawn_detached_env ~argv:(Cell_isolation_service.wrap ~cell_id ~cell [ bin; "--profile"; profile; "--port"; string_of_int p; "--no-open" ]) ~env ~log_path:(Filename.concat (Cell_lifecycle_service.run_dir ~root cell_id) "dsh.log") ~pidfile:(Filename.concat (Cell_lifecycle_service.run_dir ~root cell_id) "dsh.pid")); true) in
                      let ready = if ok then (if Cell_isolation_service.active ~cell:c then let deadline = Unix.gettimeofday () +. 30.0 in let rec w () = if Cell_probe_service.port_open ~root ~cell_id ~port:p ~host:"127.0.0.1" ~timeout:0.5 then true else if Unix.gettimeofday () >= deadline then false else (Unix.sleepf 0.25; w ()) in w () else Host_executor.wait_port ~port:p ~secs:30.0 ()) else false in
                      if ready then (match ok_step "engine" (`Assoc []) with Ok () -> loop rest | Error e -> Error e)
                      else fail "dsh" "dsh_start failed")
              | "seed" -> (
                  match State_store.read_cell root cell_id with
                  | Error e -> fail "seed" e
                  | Ok c ->
                      let cdir = State_store.cell_dir root cell_id in
                      let c2s = port_of_cell c "xmpp_c2s" 5222 in
                      let domain = match Json_util.member "xmpp" c with Some x -> Json_util.string_default "domain" x "" | None -> "" in
                      let env = Bootstrap_tail_contract.seed_env ~host:"127.0.0.1" ~port:c2s ~domain ~config_dir:(Filename.concat cdir "agent-xmpp") ~name:"cell-controller" in
                      let text = Bootstrap_tail_contract.seed_task ~cell_id in
                      let argv = [ "agent-xmpp"; "--as"; "cell-controller"; "send"; "tasks"; text ] in
                      let env_array = Array.of_list (List.map (fun (k, v) -> k ^ "=" ^ v) env) in
                      let rc, out, err = Cell_provision_service.run_command_env (Array.of_list argv) env_array in
                      if rc <> 0 then fail "seed" (if err <> "" then err else out)
                      else match ok_step "seed" (`Assoc [ ("seed", `String "posted to #tasks") ]) with
                      | Error e -> Error e
                      | Ok () ->
                          if skip_online_wait || online_wait ~root ~cell_id ~timeout:online_timeout then
                            (if skip_online_wait then loop rest else match ok_step "online" (Bootstrap_tail_contract.online_wait_detail ~timeout:online_timeout) with Ok () -> loop rest | Error e -> Error e)
                          else fail "seed" (Bootstrap_tail_contract.online_timeout_error ~timeout:online_timeout))
              | "register" -> (
                  let c = match State_store.read_cell root cell_id with Ok c -> c | Error _ -> cell in
                  let runtime = Paths.runtime_of_root root in
                  let fleet_path = Fleet_register_contract.fleet_path ~runtime in
                  let fleet = match State_store.read_json fleet_path with Ok j -> j | Error _ -> Fleet_register_contract.fleet_default in
                  let rec_ = Fleet_register_contract.register_record ~cell_id ~tier:(Json_util.string_default "tier" c "same-uid") ~domain:(Comms_service.domain_of_cell c) ~port_base:(Json_util.int_default "port_base" c 0) ~display_base:(Json_util.int_default "display_base" c 0) ~registered_at:(Json_util.now_iso ()) in
                  State_store.atomic_write fleet_path (Fleet_register_contract.register ~fleet ~cell_id ~record:rec_);
                  match ok_step "register" (`Assoc []) with Ok () -> loop rest | Error e -> Error e)
              | _ -> loop rest)
        in
        match loop steps with
        | Error e -> e
        | Ok () -> (
            let c = match State_store.read_cell root cell_id with Ok c -> c | Error _ -> cell in
            let ttl = match Json_util.member "lifecycle" c with Some l -> Json_util.string_default "ttl" l "8h" | None -> "8h" in
            let expires = Unix.gettimeofday () +. duration_seconds ttl in
            let updated =
              match c with
              | `Assoc f ->
                  let life = match List.assoc_opt "lifecycle" f with Some (`Assoc x) -> x | _ -> [] in
                  let life = ("expires_at", `String (Json_util.iso_of_time expires)) :: ("last_activity", `String (Json_util.now_iso ())) :: List.remove_assoc "expires_at" (List.remove_assoc "last_activity" life) in
                  `Assoc (("status", `String "active") :: ("lifecycle", `Assoc life) :: List.remove_assoc "status" (List.remove_assoc "lifecycle" f))
              | _ -> c
            in
            State_store.write_cell root cell_id updated;
            ignore (Audit_store.append_cell root cell_id ~action:"cell.bootstrap_ok" ~detail:(`Assoc [ ("steps", `List (List.map (fun s -> `String s) (List.sort String.compare steps))) ]));
            Bootstrap_contract.active_response ~cell_id)
