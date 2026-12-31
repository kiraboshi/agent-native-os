(** Real DSH session/prompt orchestration over the cell HTTP API. *)

let token_for_cell ~cell_dir =
  let run = Filename.concat cell_dir "run" in
  let read name = Option.value ~default:"" (State_store.read_file (Filename.concat run name)) in
  match Dsh_token_contract.latest_token ~dsh_log:(read "dsh.log") ~supervisor_log:(read "supervisor.log") with
  | Some tok ->
      let path = Filename.concat cell_dir "dsh-token" in
      State_store.rec_mkdir cell_dir;
      let oc = open_out_gen [ Open_creat; Open_trunc; Open_wronly; Open_binary ] 0o600 path in
      output_string oc tok;
      close_out oc;
      Some tok
  | None -> (
      match State_store.read_file (Filename.concat cell_dir "dsh-token") with
      | Some t when String.trim t <> "" -> Some (String.trim t)
      | _ -> None)

let http_request ~cell_dir ~port ~method_ ~path ~headers ~body =
  match token_for_cell ~cell_dir with
  | None -> Error "no DSH launch token (is the cell DSH running? see run/dsh.log)"
  | Some _ -> (
      try
        let r = Http_client.request ~host:"127.0.0.1" ~port ~method_ ~path ~headers ~body ~timeout:10.0 in
        Ok r
      with e -> Error (Printexc.to_string e))

let http_request_cell ~root ~cell_id ~port ~method_ ~path ~headers ~body =
  match State_store.read_cell root cell_id with
  | Ok cell when Cell_isolation_service.active ~cell ->
      let hdrs = String.concat ", " (List.map (fun (k, v) -> Printf.sprintf "%S: %S" k v) headers) in
      let body_s = Option.value ~default:"" body in
      let script = Printf.sprintf "import json,urllib.request,urllib.error,sys\nreq=urllib.request.Request('http://127.0.0.1:%d%s',data=%S.encode(),headers={%s},method=%S)\nclass NR(urllib.request.HTTPRedirectHandler):\n def redirect_request(self,*a,**k): return None\nop=urllib.request.build_opener(NR)\ntry:\n r=op.open(req,timeout=10); code=r.status; h=dict(r.headers.items()); text=r.read().decode('utf-8','replace')\nexcept urllib.error.HTTPError as e:\n code=e.code; h=dict(e.headers.items()); text=e.read().decode('utf-8','replace')\nsys.stdout.write(json.dumps({'code':code,'headers':h,'body':text}))" port path body_s hdrs method_ in
      let stdout, rc = Cell_probe_service.probe ~root ~cell_id ~script ~timeout:15.0 in
      if rc <> 0 then Error (String.trim stdout)
      else (try
        let j = Yojson.Safe.from_string (String.trim stdout) in
        let status = Json_util.int_default "code" j 0 in
        let body = Json_util.string_default "body" j "" in
        let hs = match Json_util.member "headers" j with Some (`Assoc f) -> List.map (fun (k, v) -> (String.lowercase_ascii k, match v with `String s -> s | _ -> "")) f | _ -> [] in
        Ok { Dsh_api.status; headers = hs; body }
      with e -> Error (Printexc.to_string e))
  | _ -> (try Ok (Http_client.request ~host:"127.0.0.1" ~port ~method_ ~path ~headers ~body ~timeout:10.0) with e -> Error (Printexc.to_string e))

let connect ~root ~cell_id ~cell_dir ~port =
  match token_for_cell ~cell_dir with
  | None -> Error "no DSH launch token (is the cell DSH running? see run/dsh.log)"
  | Some tok -> (
      let path = Dsh_api.connect_path tok in
      match http_request_cell ~root ~cell_id ~port ~method_:"GET" ~path ~headers:[] ~body:None with
      | Error e -> Error e
      | Ok r -> Dsh_api.connect_cookie r)

let rpc ~root ~cell_id ~port ~endpoint ~args ~cookie =
  let rpc_id = "rpc-" ^ String.sub (Digest.to_hex (Digest.string (string_of_float (Unix.gettimeofday ())))) 0 16 in
  let body = Yojson.Safe.to_string (Dsh_api.rpc_body ~rpc_id ~endpoint ~args) in
  let headers = [ ("Content-Type", "application/json"); ("Cookie", cookie) ] in
  match http_request_cell ~root ~cell_id ~port ~method_:"POST" ~path:(Dsh_api.rpc_path endpoint) ~headers ~body:(Some body) with
  | Error e -> Error e
  | Ok response -> (
      match Dsh_api.parse_rpc_response ~endpoint ~rpc_id response with
      | Error e -> Error e
      | Ok r -> Ok r.Dsh_api.value)

let ensure_session ~root ~cell_id ~cell ~port ~cookie =
  match Dsh_session_contract.root_session_id ~cell with
  | Some sid -> Ok sid
  | None -> (
      let cell_dir = State_store.cell_dir root cell_id in
      let workspace = Filename.concat cell_dir "workspace" in
      State_store.rec_mkdir workspace;
      match rpc ~root ~cell_id ~port ~endpoint:"session/create" ~args:(Dsh_api.ensure_session_request ~workspace) ~cookie with
      | Error e -> Error e
      | Ok value -> (
          match Dsh_api.session_id_from_value value with
          | Error e -> Error e
          | Ok sid ->
              let updated = Dsh_session.root_session_update ~cell ~session_id:sid in
              State_store.write_cell root cell_id updated;
              Ok sid))

let dsh_port ~isolated ~cell = if isolated then 30 + 3080 else (match Json_util.member "ports" cell with Some p -> Json_util.int_default "dsh_web" p 0 | None -> 0)

let session ~root ~cell_id =
  match State_store.read_cell root cell_id with
  | Error e -> Json_util.error "no_such_cell" e
  | Ok cell -> (
      let cell_dir = State_store.cell_dir root cell_id in
      let iso = Cell_isolation_service.active ~cell in
      let port = dsh_port ~isolated:iso ~cell in
      match connect ~root ~cell_id ~cell_dir ~port with
      | Error e -> Dsh_session_contract.session_failed e
      | Ok cookie -> (
          match ensure_session ~root ~cell_id ~cell ~port ~cookie with
          | Error e -> Dsh_session_contract.session_failed e
          | Ok sid ->
              ignore (Audit_store.append_cell root cell_id ~action:"dsh.session" ~detail:(`Assoc [ ("session_id", `String sid) ]));
              Dsh_session_contract.session_response ~cell_id ~session_id:sid))

let prompt ~root ~cell_id ~text ~mode ~session_id =
  if text = "" then Json_util.error "prompt_missing" "cell dsh prompt needs --text <prompt>"
  else
  match State_store.read_cell root cell_id with
  | Error e -> Json_util.error "no_such_cell" e
  | Ok cell -> (
      let cell_dir = State_store.cell_dir root cell_id in
      let iso = Cell_isolation_service.active ~cell in
      let port = dsh_port ~isolated:iso ~cell in
      match connect ~root ~cell_id ~cell_dir ~port with
      | Error e -> Dsh_session_contract.prompt_failed e
      | Ok cookie -> (
          let sid_result = match session_id with Some s -> Ok s | None -> ensure_session ~root ~cell_id ~cell ~port ~cookie in
          match sid_result with
          | Error e -> Dsh_session_contract.prompt_failed e
          | Ok sid ->
              let request_id = "cell-" ^ String.sub (Digest.to_hex (Digest.string (string_of_float (Unix.gettimeofday ())))) 0 16 in
              let args = Dsh_api.prompt_request ~request_id ~session_id:sid ~mode ~text in
              match rpc ~root ~cell_id ~port ~endpoint:"session/prompt" ~args ~cookie with
              | Error e -> Dsh_session_contract.prompt_failed e
              | Ok value ->
                  let accepted = Json_util.bool_default "accepted" value false in
                  ignore (Audit_store.append_cell root cell_id ~action:"dsh.prompt" ~detail:(Dsh_session_contract.prompt_audit ~session_id:sid ~request_id ~accepted));
                  Dsh_session_contract.prompt_response ~cell_id ~accepted ~session_id:sid ~request_id))
