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

let rec copy_tree src dst =
  if Sys.file_exists src then (
    let st = Unix.stat src in
    if st.st_kind = Unix.S_DIR then (
      State_store.rec_mkdir dst;
      Array.iter (fun n -> copy_tree (Filename.concat src n) (Filename.concat dst n)) (Sys.readdir src))
    else if st.st_kind = Unix.S_REG then (
      State_store.rec_mkdir (Filename.dirname dst);
      let data = State_store.read_file src in
      match data with Some d -> let oc = open_out_bin dst in output_string oc d; close_out oc | None -> ()))

let stage_msgboard ~root =
  let home = Option.value ~default:"/root" (Sys.getenv_opt "HOME") in
  let src_base = Msgboard_paths.source_base home in
  let src_dir = Msgboard_paths.source_src home in
  let sp_dir = Filename.concat (Filename.concat (Filename.concat (Filename.concat src_base "venv") "lib") "python3.14") "site-packages" in
  let stage = Msgboard_paths.stage_dir (Paths.runtime_of_root root) in
  let marker = Msgboard_paths.staged_marker (Paths.runtime_of_root root) in
  if Sys.file_exists marker && Sys.file_exists (Filename.concat (Filename.concat stage "src") "msgboard") then Some stage
  else if not (Sys.file_exists src_dir && Sys.file_exists sp_dir) then None
  else (
    copy_tree src_dir (Filename.concat stage "src");
    copy_tree sp_dir (Filename.concat stage "sp");
    let oc = open_out marker in output_string oc (Json_util.now_iso ()); close_out oc;
    Some stage)

let sandbox_python () =
  let home = Option.value ~default:"/root" (Sys.getenv_opt "HOME") in
  let cands = Msgboard_paths.sandbox_python_candidates home in
  let resolve p =
    try
      let real = Unix.realpath p in
      if String.starts_with ~prefix:"/nix/store/" real && Sys.file_exists real then Some real else None
    with _ -> None
  in
  match List.find_map resolve cands with
  | Some p -> Some p
  | None ->
      let hits =
        try
          Sys.readdir "/nix/store" |> Array.to_list
          |> List.filter (fun n -> (try ignore (Str.search_forward (Str.regexp "python3-3[.]14") n 0); true with Not_found -> false))
          |> List.sort String.compare
          |> List.filter_map (fun n ->
                 let p = Filename.concat (Filename.concat (Filename.concat "/nix/store" n) "bin") "python3.14" in
                 if Sys.file_exists p then Some p else None)
        with _ -> []
      in
      match hits with h :: _ -> Some h | [] -> None

let argv_for ~root ~cell =
  if Cell_isolation_service.active ~cell then
    match stage_msgboard ~root with
    | None -> None
    | Some stage -> (
        match sandbox_python () with
        | None -> None
        | Some py ->
            let src = Filename.concat stage "src" in
            let sp = Filename.concat stage "sp" in
            Some (Msgboard_argv_contract.isolated_argv ~stage_src:src ~stage_sp:sp ~python:py))
  else match find_binary () with Some b -> Some (Msgboard_argv_contract.direct_argv ~binary:b) | None -> None

let http_request ~port ~method_ ~path ~headers ~body =
  Http_client.request ~host:"127.0.0.1" ~port ~method_ ~path ~headers ~body ~timeout:3.0

let operator_token ~root ~cell_id =
  match State_store.read_file (operator_token_path ~root ~cell_id) with
  | Some t when String.trim t <> "" -> Some (String.trim t)
  | _ -> None

let tokens_path ~root ~cell_id =
  Filename.concat (Filename.concat (Filename.concat (State_store.cell_dir root cell_id) "comms") "msgboard") "agent-tokens.json"

let request_for_cell ~root ~cell_id ~cell ~port ~method_ ~path ~headers ~body =
  if Cell_isolation_service.active ~cell then (
    let body_s = Option.value ~default:"" body in
    let hdr = List.map (fun (k, v) -> Printf.sprintf "%S: %S" k v) headers |> String.concat ", " in
    let script = Printf.sprintf "import urllib.request,sys\nreq=urllib.request.Request('http://127.0.0.1:%d%s',data=%S.encode(),headers={%s},method=%S)\nwith urllib.request.urlopen(req,timeout=3) as r: sys.stdout.write(r.read().decode())" port path body_s hdr method_ in
    let stdout, rc = Cell_probe_service.probe ~root ~cell_id ~script ~timeout:8.0 in
    if rc <> 0 then { Dsh_api.status = 0; body = stdout; headers = [] } else { Dsh_api.status = 200; body = stdout; headers = [] })
  else http_request ~port ~method_ ~path ~headers ~body

let issue_agent_token ~root ~cell_id ~agent_name =
  match operator_token ~root ~cell_id with
  | None -> None
  | Some tok ->
      let cell = match State_store.read_cell root cell_id with Ok c -> c | Error _ -> `Assoc [] in
      let iso = Cell_isolation_service.active ~cell in
      let mport = if iso then 8080 else port_of_cell cell "msgboard" 8080 in
      let tokens = match State_store.read_json (tokens_path ~root ~cell_id) with Ok j -> j | Error _ -> `Assoc [] in
      (match Msgboard_tokens_contract.existing_token ~tokens ~agent:agent_name with
      | Some t -> Some t
      | None -> (
          let invite_body = Msgboard_tokens_contract.invite_body ~cell_id ~agent_name in
          let auth = [ Msgboard_http_contract.auth_header ~token:tok; ("Content-Type", "application/json") ] in
          match request_for_cell ~root ~cell_id ~cell ~port:mport ~method_:"POST" ~path:Msgboard_http_contract.invites_path ~headers:auth ~body:(Some (Yojson.Safe.to_string invite_body)) with
          | { Dsh_api.status = 200; body; _ } -> (
              let code = match Yojson.Safe.from_string body with `Assoc f -> (match List.assoc_opt "code" f with Some (`String c) -> Some c | _ -> None) | _ -> None in
              match code with
              | None -> None
              | Some code -> (
                  let join_body = Msgboard_tokens_contract.join_body ~code ~agent_name in
                  let headers = [ ("Content-Type", "application/json") ] in
                  match request_for_cell ~root ~cell_id ~cell ~port:mport ~method_:"POST" ~path:Msgboard_http_contract.join_path ~headers ~body:(Some (Yojson.Safe.to_string join_body)) with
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
  let iso = Cell_isolation_service.active ~cell in
  let mport = if iso then 8080 else port_of_cell cell "msgboard" 8080 in
  let data = board_data_dir ~root ~cell_id in
  State_store.rec_mkdir data;
  match argv_for ~root ~cell with
  | None -> Json_util.with_ok true (`Assoc [ ("skipped", `String "msgboard binary not found (set AGENTCTL_MSGBOARD_BIN)") ])
  | Some argv_base ->
      let db = Filename.concat data "board.db" in
      if not (Sys.file_exists db) then
        ignore (Cell_provision_service.run_command (Array.of_list (argv_base @ [ "init"; "--data-dir"; data ])));
      let argv = argv_base @ [ "serve"; "--data-dir"; data; "--host"; "127.0.0.1"; "--port"; string_of_int mport ] in
      let pid = Host_executor.spawn_detached ~argv:(Cell_isolation_service.wrap ~cell_id ~cell argv) ~log_path:(Filename.concat (Filename.concat (State_store.cell_dir root cell_id) "run") "msgboard.log") ~pidfile:(Filename.concat (Filename.concat (State_store.cell_dir root cell_id) "run") "msgboard.pid") in
      let ok = Host_executor.wait_port ~port:mport ~secs:20.0 () in
      if not ok then Json_util.error "comms_failed" (Printf.sprintf "msgboard did not open %d" mport)
      else (
        ignore (issue_agent_token ~root ~cell_id ~agent_name:"cell-lead");
        ignore (issue_agent_token ~root ~cell_id ~agent_name:"cell-controller");
        Json_util.with_ok true (`Assoc [ ("port", `Int mport); ("pid", `Int pid); ("operator_token", `String (operator_token_path ~root ~cell_id)) ]))

let stop ~root ~cell_id =
  Host_executor.stop_pidfile (Filename.concat (Filename.concat (State_store.cell_dir root cell_id) "run") "msgboard.pid")
