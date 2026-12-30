(** P2 real messageboard lifecycle and token provisioning. *)

let port_of_cell cell name default =
  match Json_util.member "ports" cell with
  | Some (`Assoc f) -> (match List.assoc_opt name f with Some (`Int i) -> i | _ -> default)
  | _ -> default

let board_data_dir ~root ~cell_id =
  Filename.concat (Filename.concat (Filename.concat (State_store.cell_dir root cell_id) "comms") "msgboard") "board-data"

let operator_token_path ~root ~cell_id = Filename.concat (board_data_dir ~root ~cell_id) "operator.token"

let find_binary () =
  match Sys.getenv_opt "AGENTCTL_MSGBOARD_BIN" with
  | Some p when p <> "" && Sys.file_exists p -> Some p
  | _ ->
      let home = Option.value ~default:"/root" (Sys.getenv_opt "HOME") in
      let cands =
        [
          Filename.concat home "Documents/deepseek-harness/default-workspace/fleet/fireworks-deepseek/msgboard/venv/bin/msgboard";
          Filename.concat home ".local/bin/msgboard";
        ]
      in
      let found = List.find_opt (fun p -> Sys.file_exists p && not (Sys.is_directory p)) cands in
      (match found with
      | Some p -> Some p
      | None ->
          let path = Option.value ~default:"/usr/bin:/bin" (Sys.getenv_opt "PATH") in
          String.split_on_char ':' path |> List.find_map (fun d ->
              let p = Filename.concat d "msgboard" in
              if Sys.file_exists p && not (Sys.is_directory p) then Some p else None))

let http_request ~port ~method_ ~path ~headers ~body =
  Http_client.request ~host:"127.0.0.1" ~port ~method_ ~path ~headers ~body ~timeout:3.0

let operator_token ~root ~cell_id =
  match State_store.read_file (operator_token_path ~root ~cell_id) with
  | Some t when String.trim t <> "" -> Some (String.trim t)
  | _ -> None

let tokens_path ~root ~cell_id =
  Filename.concat (Filename.concat (Filename.concat (State_store.cell_dir root cell_id) "comms") "msgboard") "agent-tokens.json"

let issue_agent_token ~root ~cell_id ~agent_name =
  match operator_token ~root ~cell_id with
  | None -> None
  | Some tok ->
      let mport = port_of_cell (match State_store.read_cell root cell_id with Ok c -> c | Error _ -> `Assoc []) "msgboard" 8080 in
      let tokens = match State_store.read_json (tokens_path ~root ~cell_id) with Ok j -> j | Error _ -> `Assoc [] in
      (match Msgboard_tokens_contract.existing_token ~tokens ~agent:agent_name with
      | Some t -> Some t
      | None -> (
          let invite_body = Msgboard_tokens_contract.invite_body ~cell_id ~agent_name in
          let auth = [ Msgboard_http_contract.auth_header ~token:tok; ("Content-Type", "application/json") ] in
          match http_request ~port:mport ~method_:"POST" ~path:Msgboard_http_contract.invites_path ~headers:auth ~body:(Some (Yojson.Safe.to_string invite_body)) with
          | { Dsh_api.status = 200; body; _ } -> (
              let code = match Yojson.Safe.from_string body with `Assoc f -> (match List.assoc_opt "code" f with Some (`String c) -> Some c | _ -> None) | _ -> None in
              match code with
              | None -> None
              | Some code -> (
                  let join_body = Msgboard_tokens_contract.join_body ~code ~agent_name in
                  let headers = [ ("Content-Type", "application/json") ] in
                  match http_request ~port:mport ~method_:"POST" ~path:Msgboard_http_contract.join_path ~headers ~body:(Some (Yojson.Safe.to_string join_body)) with
                  | { Dsh_api.status = 200; body; _ } -> (
                      let token = match Yojson.Safe.from_string body with `Assoc f -> (match List.assoc_opt "token" f with Some (`String t) -> Some t | _ -> None) | _ -> None in
                      let principal = match Yojson.Safe.from_string body with `Assoc f -> (match List.assoc_opt "principal" f with Some (`Assoc p) -> (match List.assoc_opt "id" p with Some (`String id) -> Some id | _ -> None) | _ -> None) | _ -> None in
                      match token with
                      | None -> None
                      | Some t ->
                          let rec_ = Msgboard_tokens_contract.token_record ~token:t ~principal ~issued_at:(Json_util.now_iso ()) in
                          let updated = Msgboard_tokens_contract.add_token ~tokens ~agent_name ~record:rec_ in
                          State_store.atomic_write ~mode:0o600 (tokens_path ~root ~cell_id) updated;
                          Some t)
                  | _ -> None))
          | _ -> None))

let start ~root ~cell_id ~cell =
  let mport = port_of_cell cell "msgboard" 8080 in
  let data = board_data_dir ~root ~cell_id in
  State_store.rec_mkdir data;
  match find_binary () with
  | None -> Json_util.with_ok true (`Assoc [ ("skipped", `String "msgboard binary not found (set AGENTCTL_MSGBOARD_BIN)") ])
  | Some binary ->
      let db = Filename.concat data "board.db" in
      if not (Sys.file_exists db) then
        ignore (Cell_provision_service.run_command [| binary; "init"; "--data-dir"; data |]);
      let argv = [ binary; "serve"; "--data-dir"; data; "--host"; "127.0.0.1"; "--port"; string_of_int mport ] in
      let pid = Host_executor.spawn_detached ~argv:(Cell_isolation_service.wrap ~cell_id ~cell argv) ~log_path:(Filename.concat (Filename.concat (State_store.cell_dir root cell_id) "run") "msgboard.log") ~pidfile:(Filename.concat (Filename.concat (State_store.cell_dir root cell_id) "run") "msgboard.pid") in
      let ok = Host_executor.wait_port ~port:mport ~secs:20.0 () in
      if not ok then Json_util.error "comms_failed" (Printf.sprintf "msgboard did not open %d" mport)
      else (
        ignore (issue_agent_token ~root ~cell_id ~agent_name:"cell-lead");
        ignore (issue_agent_token ~root ~cell_id ~agent_name:"cell-controller");
        Json_util.with_ok true (`Assoc [ ("port", `Int mport); ("pid", `Int pid); ("operator_token", `String (operator_token_path ~root ~cell_id)) ]))

let stop ~root ~cell_id =
  Host_executor.stop_pidfile (Filename.concat (Filename.concat (State_store.cell_dir root cell_id) "run") "msgboard.pid")
