(* HTTP API tests: pure routing/validation plus a real server on a Unix
   socket driven with Cohttp_eio.Client over httpunix://. *)

open Agentkb

(* ---- a fake api --------------------------------------------------------- *)

let mk_token ?(caps = [ Store_sig.Read ]) () : Store_sig.token =
  {
    token_id = "tok-1";
    token_hash = "hash";
    principal_id = "agent:a1";
    capabilities = caps;
    project_scope = None;
    memory_owner = None;
    expires_at = None;
    revoked_at = None;
  }

let mk_ctx ?caps () : Http.ctx =
  let token = mk_token ?caps () in
  {
    Http.token;
    principal =
      {
        Store_sig.principal_id = "agent:a1";
        kind = Store_sig.Agent;
        unix_uid = None;
        agentos_agent_id = Some "a1";
        role = None;
      };
  }

let fake_api () : Http.Api.t =
  {
    authenticate =
      (function
      | "sk-kb-good" -> Ok (mk_ctx ())
      | "sk-kb-revoked" -> Error (Err.make Err.Key_revoked "key revoked")
      | _ -> Error (Err.make Err.Unknown_key "unknown key"));
    health =
      (fun () ->
        Ok
          (`Assoc
             [
               ("ok", `Bool true);
               ("version", `String Version.service_version);
               ("db", `Assoc [ ("state", `String "ok") ]);
               ("indexer", `Assoc [ ("state", `String "idle") ]);
             ]));
    list_bases = (fun ~ctx:_ () -> Ok (`Assoc [ ("bases", `List []) ]));
    get_base =
      (fun ~ctx:_ ~kb ->
        if kb = "nope" then Error (Err.make Err.Unknown_base ("unknown base: " ^ kb))
        else Ok (`Assoc [ ("kb", `Assoc [ ("name", `String kb); ("class", `String "knowledge") ]) ]));
    pages_list =
      (fun ~ctx:_ ~kb ~path ~limit ~offset ->
        ignore (kb, path);
        Ok
          (`Assoc
             [
               ("pages", `List []);
               ("limit", match limit with Some l -> `Int l | None -> `Null);
               ("offset", match offset with Some o -> `Int o | None -> `Null);
             ]));
    read_page =
      (fun ~ctx:_ ~kb ~path ~max_bytes ->
        ignore (kb, max_bytes);
        Ok
          (`Assoc
             [
               ("path", `String path);
               ("content", `String "hello");
               ("class", `String "knowledge");
               ("authority", `String "local");
             ]));
    read_ref =
      (fun ~ctx:_ ~ref_ ~max_bytes ->
        ignore max_bytes;
        Ok (`Assoc [ ("ref", `String ref_); ("content", `String "x") ]));
    search =
      (fun ~ctx:_ ~kb ~q ~limit ~project ~engine ~origin ->
        ignore (kb, limit, project, engine, origin);
        if q = "" then Error (Err.make Err.Missing_required "knowledge_search requires \"q\"")
        else
          Ok
            (`Assoc
               [
                 ("query", `String q);
                 ("total", `Int 0);
                 ("backend", `String "bm25");
                 ("results", `List []);
               ]));
    search_all =
      (fun ~ctx:_ ~q ~limit ~per_kb_limit ~boundary_type ~source_mode ~project ~engine ~origin ->
        ignore (q, limit, per_kb_limit, boundary_type, source_mode, project, engine, origin);
        Ok (`Assoc [ ("query", `String q); ("searched", `Int 0); ("total", `Int 0); ("groups", `List []) ]));
    discovery = (fun ~ctx:_ ~kb ~refresh ~reindex -> ignore (kb, refresh, reindex); Ok (`Assoc []));
    discovery_all = (fun ~ctx:_ ~boundary_type ~source_mode ~refresh -> ignore (boundary_type, source_mode, refresh); Ok (`Assoc []));
    page_links = (fun ~ctx:_ ~kb ~path ~resolve -> ignore (kb, path, resolve); Ok (`Assoc [ ("source", `String path); ("links", `List []) ]));
    links_ref = (fun ~ctx:_ ~ref_ ~resolve -> ignore (ref_, resolve); Ok (`Assoc [ ("source", `String ref_); ("links", `List []) ]));
    hypertext_ref = (fun ~ctx:_ ~ref_ -> Ok (`Assoc [ ("source", `String ref_) ]));
    backlinks_ref = (fun ~ctx:_ ~ref_ ~limit -> ignore (ref_, limit); Ok (`Assoc [ ("backlinks", `List []) ]));
    entrypoints = (fun ~ctx:_ ~kb ~limit -> ignore (kb, limit); Ok (`Assoc [ ("entrypoints", `List []) ]));
    unresolved = (fun ~ctx:_ ~kb ~limit -> ignore (kb, limit); Ok (`Assoc [ ("links", `List []) ]));
    graph = (fun ~ctx:_ ~kb ~type_ -> ignore (kb, type_); Ok (`Assoc [ ("concepts", `List []) ]));
    write_page =
      (fun ~ctx:_ ~kb ~page ~content ->
        ignore (kb, page, content);
        Error (Err.make Err.Read_only "knowledge_write_page is refused: knowledge bases are Git-sourced; edit the repository and sync"));
    status = (fun ~ctx:_ () -> Ok (`Assoc [ ("database", `Assoc [ ("state", `String "ok") ]) ]));
    projects_list = (fun ~ctx:_ () -> Ok (`Assoc [ ("projects", `List []) ]));
    project_register =
      (fun ~ctx:_ ~root ~name ~ref_ ~path ~description ->
        ignore (name, ref_, path, description);
        Ok (`Assoc [ ("project", `Assoc [ ("root", `String root) ]) ]));
    project_remove = (fun ~ctx:_ ~id -> Ok (`Assoc [ ("removed", `Bool true); ("base", `String id) ]));
    base_remove = (fun ~ctx:_ ~kb -> Ok (`Assoc [ ("removed", `Bool true); ("base", `String kb) ]));
    sync = (fun ~ctx:_ ~kb ~force -> ignore (force); Ok (`Assoc [ ("knowledgeBase", `String kb); ("synced", `Bool true) ]));
    rebuild = (fun ~ctx:_ ~kb ~extractor_version ~reason -> ignore (kb, extractor_version, reason); Ok (`Assoc [ ("jobId", `Int 7) ]));
    generations = (fun ~ctx:_ ~kb -> ignore kb; Ok (`Assoc [ ("generations", `List []) ]));
    jobs = (fun ~ctx:_ ~limit ~status -> ignore (limit, status); Ok (`Assoc [ ("jobs", `List []) ]));
    content_resolve = (fun ~ctx:_ ~kb ~path ~revision -> ignore (kb, revision); Ok (`Assoc [ ("path", `String path) ]));
    memory_sync = (fun ~ctx:_ () -> Ok (`Assoc [ ("kind", `String "memory-sync") ]));
    memory_wake =
      (fun ~ctx:_ ~project ~cwd ~max_lines ~max_bytes ~verbatim_lines ->
        ignore (project, cwd, max_lines, max_bytes, verbatim_lines);
        Ok (`Assoc [ ("kind", `String "memory-wake") ]));
  }

let meta () : Http.meta =
  let api = fake_api () in
  {
    Http.api;
    version = Version.service_version;
    health = api.health;
    allowed_origins = [];
  }

let req ?(meth = `GET) ?(query = "") ?auth ?(body = "") path : Http.request =
  { Http.meth; path; query; authorization = auth; body }

let code_of (r : Http.response) =
  match Json.member_opt "error" r.body with
  | Some e -> Json.string_opt "code" e
  | None -> None

let bearer = "Bearer sk-kb-good"

(* ---- tests -------------------------------------------------------------- *)

let test_health_no_auth () =
  let r = Http.handle (meta ()) (req "/kb/health") in
  Alcotest.(check int) "status" 200 r.Http.status;
  Alcotest.(check (option string)) "ok"
    (Some "true")
    (Option.map (fun b -> string_of_bool b) (Json.bool_opt "ok" r.body))

let test_missing_key () =
  let r = Http.handle (meta ()) (req "/kb/v1/bases") in
  Alcotest.(check int) "status" 401 r.Http.status;
  Alcotest.(check (option string)) "code" (Some "missing_key") (code_of r)

let test_unknown_key () =
  let r = Http.handle (meta ()) (req ~auth:"Bearer sk-kb-nope" "/kb/v1/bases") in
  Alcotest.(check int) "status" 401 r.Http.status;
  Alcotest.(check (option string)) "code" (Some "unknown_key") (code_of r)

let test_revoked_key () =
  let r = Http.handle (meta ()) (req ~auth:"Bearer sk-kb-revoked" "/kb/v1/bases") in
  Alcotest.(check int) "status" 401 r.Http.status;
  Alcotest.(check (option string)) "code" (Some "key_revoked") (code_of r)

let test_bases_ok () =
  let r = Http.handle (meta ()) (req ~auth:bearer "/kb/v1/bases") in
  Alcotest.(check int) "status" 200 r.Http.status;
  Alcotest.(check (option string)) "no error" None (code_of r);
  match Json.member_opt "error" r.body with
  | None -> ()
  | Some e -> Alcotest.fail ("unexpected error: " ^ Json.to_string e)

let test_unknown_base_404 () =
  let r = Http.handle (meta ()) (req ~auth:bearer "/kb/v1/bases/nope") in
  Alcotest.(check int) "status" 404 r.Http.status;
  Alcotest.(check (option string)) "code" (Some "unknown_base") (code_of r)

let test_base_remove_delete () =
  let r = Http.handle (meta ()) (req ~meth:`DELETE ~auth:bearer "/kb/v1/bases/lib") in
  Alcotest.(check int) "status" 200 r.Http.status;
  Alcotest.(check (option string)) "removed" (Some "true")
    (Option.map (fun b -> string_of_bool b) (Json.bool_opt "removed" r.body));
  Alcotest.(check (option string)) "base echoed" (Some "lib") (Json.string_opt "base" r.body)

let test_unknown_query_param_400 () =
  let r =
    Http.handle (meta ())
      (req ~auth:bearer ~query:"q=x&foo=1" "/kb/v1/bases/lib/search")
  in
  Alcotest.(check int) "status" 400 r.Http.status;
  Alcotest.(check (option string)) "code" (Some "unknown_field") (code_of r)

let test_wrong_type_query_400 () =
  let r =
    Http.handle (meta ())
      (req ~auth:bearer ~query:"q=x&limit=abc" "/kb/v1/bases/lib/search")
  in
  Alcotest.(check int) "status" 400 r.Http.status;
  Alcotest.(check (option string)) "code" (Some "wrong_type") (code_of r)

let test_out_of_range_query_400 () =
  let r =
    Http.handle (meta ())
      (req ~auth:bearer ~query:"q=x&limit=0" "/kb/v1/bases/lib/search")
  in
  Alcotest.(check int) "status" 400 r.Http.status;
  Alcotest.(check (option string)) "code" (Some "out_of_range") (code_of r)

let test_missing_required_query_400 () =
  let r = Http.handle (meta ()) (req ~auth:bearer ~query:"limit=5" "/kb/v1/bases/lib/search") in
  Alcotest.(check int) "status" 400 r.Http.status;
  Alcotest.(check (option string)) "code" (Some "missing_required") (code_of r)

let test_valid_query_ok () =
  let r =
    Http.handle (meta ())
      (req ~auth:bearer ~query:"q=x&limit=5" "/kb/v1/bases/lib/search")
  in
  Alcotest.(check int) "status" 200 r.Http.status;
  Alcotest.(check (option string)) "query" (Some "x") (Json.string_opt "query" r.body)

let test_body_too_large () =
  let big = String.make (Http.max_body_bytes + 1) 'a' in
  let r = Http.handle (meta ()) (req ~meth:`POST ~auth:bearer ~body:big "/kb/v1/refs/resolve") in
  Alcotest.(check int) "status" 413 r.Http.status;
  Alcotest.(check (option string)) "code" (Some "body_too_large") (code_of r)

let test_body_unknown_field () =
  let r =
    Http.handle (meta ())
      (req ~meth:`POST ~auth:bearer ~body:{|{"ref":"lib:a","zzz":1}|} "/kb/v1/refs/resolve")
  in
  Alcotest.(check int) "status" 400 r.Http.status;
  Alcotest.(check (option string)) "code" (Some "unknown_field") (code_of r)

let test_body_wrong_type () =
  let r =
    Http.handle (meta ())
      (req ~meth:`POST ~auth:bearer ~body:{|{"ref":"lib:a","maxBytes":"100"}|} "/kb/v1/refs/resolve")
  in
  Alcotest.(check int) "status" 400 r.Http.status;
  Alcotest.(check (option string)) "code" (Some "wrong_type") (code_of r)

let test_write_page_read_only_409 () =
  let r =
    Http.handle (meta ())
      (req ~meth:`POST ~auth:bearer
         ~body:{|{"kbName":"lib","page":"a.md","content":"x"}|}
         "/kb/v1/bases/lib/write-page")
  in
  Alcotest.(check int) "status" 409 r.Http.status;
  Alcotest.(check (option string)) "code" (Some "read_only") (code_of r)

let test_path_decoding () =
  let r =
    Http.handle (meta ())
      (req ~auth:bearer "/kb/v1/bases/lib/pages/docs/hello%20world.md")
  in
  Alcotest.(check int) "status" 200 r.Http.status;
  Alcotest.(check (option string)) "path" (Some "docs/hello world.md")
    (Json.string_opt "path" r.body)

let test_unknown_endpoint_404 () =
  let r = Http.handle (meta ()) (req ~auth:bearer "/kb/v1/nothing") in
  Alcotest.(check int) "status" 404 r.Http.status;
  Alcotest.(check (option string)) "code" (Some "not_found") (code_of r)

let test_val_query_types () =
  let props =
    [ Http.Val.string ~required:true "q"; Http.Val.int ~min:1 ~max:100 "limit"; Http.Val.bool "flag" ]
  in
  (match Http.Val.query ~where:"t" ~props "q=a%20b&limit=10&flag=true" with
  | Ok [ ("q", Http.Arg.Str "a b"); ("limit", Http.Arg.Int 10); ("flag", Http.Arg.Bool true) ] ->
      ()
  | Ok _ -> Alcotest.fail "unexpected args"
  | Error e -> Alcotest.fail ("expected ok: " ^ Err.code_name e.code));
  match Http.Val.query ~where:"t" ~props "q=x&limit=10.5" with
  | Ok _ -> Alcotest.fail "float must not be accepted as integer"
  | Error e ->
      Alcotest.(check string) "code" "wrong_type" (Err.code_name e.code)

let test_val_json () =
  let props = [ Http.Val.string ~required:true "ref"; Http.Val.int ~min:1 ~max:10 "n" ] in
  (match Http.Val.json ~where:"w" ~props (`Assoc [ ("ref", `String "a"); ("n", `Int 3) ]) with
  | Ok _ -> ()
  | Error e -> Alcotest.fail ("expected ok: " ^ Err.code_name e.code));
  (match Http.Val.json ~where:"w" ~props (`Assoc [ ("ref", `String "a"); ("n", `Int 11) ]) with
  | Ok _ -> Alcotest.fail "out of range accepted"
  | Error e -> Alcotest.(check string) "range" "out_of_range" (Err.code_name e.code));
  match Http.Val.json ~where:"w" ~props (`Assoc [ ("ref", `String "a"); ("x", `Int 1) ]) with
  | Ok _ -> Alcotest.fail "unknown accepted"
  | Error e -> Alcotest.(check string) "unknown" "unknown_field" (Err.code_name e.code)

(* ---- real server over a Unix socket ------------------------------------- *)

let with_server f =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let dir = Filename.temp_file "agentkb-http-" "" in
  Sys.remove dir;
  Unix.mkdir dir 0o700;
  let sock = Filename.concat dir "kb.sock" in
  let clock = Eio.Stdenv.clock env in
  let listening =
    Http.listen ~sw net { Http.bind = sock; sock_mode = 0o600; cors_origins = [] }
  in
  let stop, stop_u = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () -> Http.serve ~stop ~clock (meta ()) listening);
  let client = Cohttp_eio.Client.make ~https:None net in
  (* cohttp-eio's httpunix:// scheme takes the socket path from the URI host
     (percent-encoded, since '/' is not valid in a host). *)
  let unix_base = "httpunix://" ^ Uri.pct_encode sock in
  let call ?(meth = `GET) ?(headers = []) ?body path =
    let uri = Uri.of_string (unix_base ^ path) in
    let headers =
      Cohttp.Header.of_list
        ([ ("host", "localhost"); ("connection", "close") ]
        @ (match body with
           | Some b -> [ ("content-length", string_of_int (String.length b)) ]
           | None -> [])
        @ headers)
    in
    let body = Option.map Eio.Flow.string_source body in
    let resp, rbody = Cohttp_eio.Client.call client ~sw ~headers ?body meth uri in
    let buf = Buffer.create 256 in
    Eio.Flow.copy rbody (Eio.Flow.buffer_sink buf);
    (Cohttp.Response.status resp, Buffer.contents buf)
  in
  Fun.protect
    ~finally:(fun () -> Eio.Promise.resolve stop_u ())
    (fun () -> f call)

let status_int s = Cohttp.Code.code_of_status s

let error_code_of_body body =
  match Json.of_string body with
  | Ok j -> (
      match Json.member_opt "error" j with
      | Some e -> Json.string_opt "code" e
      | None -> None)
  | Error _ -> None

let test_socket_roundtrip () =
  with_server (fun call ->
      let st, body = call "/kb/health" in
      Alcotest.(check int) "health 200" 200 (status_int st);
      (match Json.of_string body with
      | Ok j -> Alcotest.(check (option bool)) "ok" (Some true) (Json.bool_opt "ok" j)
      | Error m -> Alcotest.fail m);
      let st, body = call "/kb/v1/bases" in
      Alcotest.(check int) "no auth 401" 401 (status_int st);
      Alcotest.(check (option string)) "missing_key" (Some "missing_key")
        (error_code_of_body body);
      let st, _ = call ~headers:[ ("authorization", "Bearer sk-kb-good") ] "/kb/v1/bases" in
      Alcotest.(check int) "auth 200" 200 (status_int st);
      let st, body =
        call
          ~headers:[ ("authorization", "Bearer sk-kb-good") ]
          "/kb/v1/bases/lib/search?q=x&foo=1"
      in
      Alcotest.(check int) "unknown param 400" 400 (status_int st);
      Alcotest.(check (option string)) "unknown_field" (Some "unknown_field")
        (error_code_of_body body);
      let st, body =
        call ~meth:`POST
          ~headers:[ ("authorization", "Bearer sk-kb-good") ]
          ~body:(String.make (Http.max_body_bytes + 10) 'x')
          "/kb/v1/refs/resolve"
      in
      Alcotest.(check int) "too large 413" 413 (status_int st);
      Alcotest.(check (option string)) "body_too_large" (Some "body_too_large")
        (error_code_of_body body);
      let st, body =
        call ~meth:`POST
          ~headers:[ ("authorization", "Bearer sk-kb-good") ]
          ~body:{|{"ref":"lib:a"}|} "/kb/v1/refs/resolve"
      in
      Alcotest.(check int) "resolve 200" 200 (status_int st);
      (match Json.of_string body with
      | Ok j -> Alcotest.(check (option string)) "ref" (Some "lib:a") (Json.string_opt "ref" j)
      | Error m -> Alcotest.fail m);
      (* A client that omits Content-Length (node http.request on GET, the
         DSH knowledge plugin) must not be refused: GET /kb/v1/bases returns
         200, and a body-less POST still fails as invalid JSON. *)
      let st, _ =
        call ~meth:`GET
          ~headers:[ ("authorization", "Bearer sk-kb-good") ]
          "/kb/v1/bases"
      in
      Alcotest.(check int) "GET without content-length 200" 200 (status_int st);
      let st, body =
        call ~meth:`POST
          ~headers:[ ("authorization", "Bearer sk-kb-good") ]
          "/kb/v1/refs/resolve"
      in
      Alcotest.(check int) "empty POST without content-length 400" 400 (status_int st);
      Alcotest.(check (option string)) "wrong_type" (Some "wrong_type") (error_code_of_body body))

let test_memory_wake_ok () =
  let r =
    Http.handle (meta ())
      (req ~auth:bearer ~query:"project=demo&maxLines=5" "/kb/v1/memory/wake")
  in
  Alcotest.(check int) "status" 200 r.Http.status;
  Alcotest.(check (option string)) "kind" (Some "memory-wake") (Json.string_opt "kind" r.body);
  let bad =
    Http.handle (meta ())
      (req ~auth:bearer ~query:"project=demo&maxLines=0" "/kb/v1/memory/wake")
  in
  Alcotest.(check int) "out of range" 400 bad.Http.status

(* Bounded request timeout and connection cap tests over real HTTP on a Unix socket. *)
let with_server_opts ?(request_timeout = 20.) ?(max_connections = 256)
    ?(health_for_clock = fun _ () -> Ok (`Assoc [ ("ok", `Bool true) ])) f =
  let result =
    Eio_main.run @@ fun env ->
    Eio.Switch.run @@ fun sw ->
    let net = Eio.Stdenv.net env in
    let clock = Eio.Stdenv.clock env in
    let dir = Filename.temp_file "agentkb-http-to-" "" in
    Sys.remove dir;
    Unix.mkdir dir 0o700;
    let sock = Filename.concat dir "kb.sock" in
    let listening =
      Http.listen ~sw net { Http.bind = sock; sock_mode = 0o600; cors_origins = [] }
    in
    let stop, stop_u = Eio.Promise.create () in
    let base_meta = meta () in
    let m : Http.meta =
      { base_meta with health = (fun () -> health_for_clock clock ()) }
    in
    let client = Cohttp_eio.Client.make ~https:None net in
    let unix_base = "httpunix://" ^ Uri.pct_encode sock in
    let call ~sw ?(meth = `GET) ?(headers = []) path =
      let uri = Uri.of_string (unix_base ^ path) in
      let headers =
        Cohttp.Header.of_list ([ ("host", "localhost"); ("connection", "close") ] @ headers)
      in
      let resp, rbody = Cohttp_eio.Client.call client ~sw ~headers meth uri in
      let buf = Buffer.create 256 in
      Eio.Flow.copy rbody (Eio.Flow.buffer_sink buf);
      (Cohttp.Code.code_of_status (Cohttp.Response.status resp), Buffer.contents buf)
    in
    let dir_holder = dir in
    let result =
      (fun () ->
        let exception Done_server in
        (try
           Eio.Switch.run (fun ssw ->
               Eio.Fiber.fork ~sw:ssw (fun () ->
                   Http.serve ~stop ~clock ~request_timeout ~max_connections m listening);
               let call ?meth ?headers path = call ~sw:ssw ?meth ?headers path in
               f ~clock call;
               Eio.Promise.resolve stop_u ();
               raise Done_server)
         with Done_server -> ()))
        ()
    in
    (result, dir_holder, sock)
  in
  let result, dir, sock = result in
  (* Outer switch (and its listener) has closed; Eio unlinked sock on close. *)
  (try Sys.remove sock with Sys_error _ -> ());
  (try Unix.rmdir dir with Unix.Unix_error _ -> ());
  result

let test_socket_handler_timeout () =
  let slow = ref true in
  with_server_opts ~request_timeout:0.25
    ~health_for_clock:(fun clock () ->
      if !slow then (
        Eio.Time.sleep clock 2.0;
        Ok (`Assoc [ ("ok", `Bool true) ]))
      else Ok (`Assoc [ ("ok", `Bool true) ]))
    (fun ~clock call ->
      let t0 = Eio.Time.now clock in
      let st, body = call "/kb/health" in
      let elapsed = Eio.Time.now clock -. t0 in
      Alcotest.(check int) "slow /kb/health returns 503" 503 st;
      Alcotest.(check bool) "returns quickly after timeout budget" true (elapsed < 1.5);
      ignore body;
      (* Authenticated route that exercises authenticate + handler too. *)
      slow := true;
      let st2, _ = call ~headers:[ ("authorization", "Bearer sk-kb-good") ] "/kb/health" in
      Alcotest.(check int) "still 503 on repeated slow request" 503 st2;
      (* After timeouts, server must keep serving normal requests immediately. *)
      slow := false;
      let st3, _ = call "/kb/health" in
      Alcotest.(check int) "server healthy after timeouts" 200 st3)

let test_socket_max_connections () =
  let active = ref 0 in
  let max_seen = ref 0 in
  with_server_opts ~max_connections:2
    ~health_for_clock:(fun clock () ->
      active := !active + 1;
      if !active > !max_seen then max_seen := !active;
      Eio.Time.sleep clock 0.15;
      active := !active - 1;
      Ok (`Assoc [ ("ok", `Bool true) ]))
    (fun ~clock:_ call ->
      Eio.Fiber.all (List.init 8 (fun _ -> fun () -> ignore (call "/kb/health"))) |> ignore;
      Alcotest.(check int) "at most 2 handlers overlap" 2 !max_seen)

let () =
  Alcotest.run "agentkb http"
    [
      ( "pure",
        [
          Alcotest.test_case "health no auth" `Quick test_health_no_auth;
          Alcotest.test_case "missing key" `Quick test_missing_key;
          Alcotest.test_case "unknown key" `Quick test_unknown_key;
          Alcotest.test_case "revoked key" `Quick test_revoked_key;
          Alcotest.test_case "bases ok" `Quick test_bases_ok;
          Alcotest.test_case "unknown base 404" `Quick test_unknown_base_404;
          Alcotest.test_case "base remove DELETE" `Quick test_base_remove_delete;
          Alcotest.test_case "unknown query param 400" `Quick test_unknown_query_param_400;
          Alcotest.test_case "wrong type query 400" `Quick test_wrong_type_query_400;
          Alcotest.test_case "out of range query 400" `Quick test_out_of_range_query_400;
          Alcotest.test_case "missing required query 400" `Quick test_missing_required_query_400;
          Alcotest.test_case "valid query ok" `Quick test_valid_query_ok;
          Alcotest.test_case "body too large 413" `Quick test_body_too_large;
          Alcotest.test_case "body unknown field" `Quick test_body_unknown_field;
          Alcotest.test_case "body wrong type" `Quick test_body_wrong_type;
          Alcotest.test_case "write-page 409" `Quick test_write_page_read_only_409;
          Alcotest.test_case "path decoding" `Quick test_path_decoding;
          Alcotest.test_case "unknown endpoint 404" `Quick test_unknown_endpoint_404;
          Alcotest.test_case "val query types" `Quick test_val_query_types;
          Alcotest.test_case "val json" `Quick test_val_json;
          Alcotest.test_case "memory wake ok" `Quick test_memory_wake_ok;
        ] );
      ( "socket",
        [
          Alcotest.test_case "roundtrip" `Quick test_socket_roundtrip;
          Alcotest.test_case "slow handler times out with 503 and server recovers" `Quick
            test_socket_handler_timeout;
          Alcotest.test_case "max_connections bounds concurrent handlers" `Quick
            test_socket_max_connections;
        ] );
    ]
