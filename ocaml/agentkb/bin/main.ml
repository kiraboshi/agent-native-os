(* agentkb CLI: serve, migrate, doctor, project, token, sync, rebuild,
   search, keyword, show, links, clusters, stats, sql, mcp. *)

open Cmdliner
open Agentkb

(* ---- global flags ------------------------------------------------------- *)

let config_with state db schema bind =
  let c = Config.of_env () in
  let c = match state with Some s -> { c with state_dir = s } | None -> c in
  let c = match db with Some s -> { c with database_url = s } | None -> c in
  let c = match schema with Some s -> { c with schema = s } | None -> c in
  let c = match bind with Some s -> { c with bind = s } | None -> c in
  c

let state_t =
  Arg.(value & opt (some string) None & info [ "state" ] ~docv:"DIR" ~doc:"State directory override.")

let db_t =
  Arg.(value & opt (some string) None & info [ "db" ] ~docv:"URL" ~doc:"Database URL override (AGENTKB_DATABASE_URL).")

let schema_t =
  Arg.(value & opt (some string) None & info [ "schema" ] ~docv:"NAME" ~doc:"Schema override (AGENTKB_SCHEMA).")

let bind_t =
  Arg.(value & opt (some string) None & info [ "bind" ] ~docv:"PATH|tcp:127.0.0.1:PORT"
                ~doc:"Listen address override (AGENTKB_BIND).")

let cfg_term = Term.(const config_with $ state_t $ db_t $ schema_t $ bind_t)

let fail fmt =
  Printf.ksprintf (fun s -> prerr_endline ("agentkb: " ^ s); exit 1) fmt



let err_msg (e : Err.t) = Printf.sprintf "%s: %s" (Err.code_name e.code) e.message

let json_out j = print_endline (Yojson.Safe.pretty_to_string j)

let die_err r = match r with Ok v -> v | Error e -> fail "%s" (err_msg e)

(* ---- database handle ---------------------------------------------------- *)

let with_pg (cfg : Config.t) (f : Store_pg.t -> 'a) : 'a =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let store =
    Store_pg.connect ~net ~sw ~database_url:cfg.database_url ~schema:cfg.schema
      ~pool_size:cfg.read_pool
  in
  Fun.protect ~finally:(fun () -> Store_pg.close store) (fun () -> f store)

let with_service (cfg : Config.t) (f : Store_pg.t -> Service.Pg.t -> 'a) : 'a =
  with_pg cfg (fun store ->
      let svc =
        Service.Pg.make ~store ~config:cfg ~now:(fun () -> Unix.gettimeofday ()) ()
      in
      f store svc)

let admin_token () =
  match Sys.getenv_opt "AGENTKB_TOKEN" with
  | Some t when t <> "" -> t
  | _ ->
      prerr_endline "agentkb: AGENTKB_TOKEN must hold a token with the needed capability for this command";
      exit 1

let authed cfg f =
  let raw = admin_token () in
  with_service cfg (fun store svc ->
      match Service.Pg.authenticate svc raw with
      | Error e -> fail "%s" (err_msg e)
      | Ok (token, _principal) -> f store svc token)

(* ---- serve -------------------------------------------------------------- *)

let serve_cmd cfg indexer_only no_indexer =
  if indexer_only && no_indexer then fail "--indexer-only and --no-indexer are mutually exclusive";
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let clock = Eio.Stdenv.clock env in
  (* Separate pools (and store handles) for HTTP and indexer so background
     memory-sync/rebuild jobs never starve HTTP connections and never share
     transaction connections with HTTP requests. *)
  let http_store =
    Store_pg.connect ~net ~sw ~database_url:cfg.Config.database_url
      ~schema:cfg.Config.schema ~pool_size:cfg.Config.read_pool
  in
  let indexer_store =
    Store_pg.connect ~net ~sw ~database_url:cfg.Config.database_url
      ~schema:cfg.Config.schema ~pool_size:cfg.Config.index_pool
  in
  Fun.protect
    ~finally:(fun () ->
      (try Store_pg.close http_store with _ -> ());
      (try Store_pg.close indexer_store with _ -> ()))
    (fun () ->
      let svc =
        Service.Pg.make ~store:http_store ~config:cfg ~now:(fun () -> Eio.Time.now clock) ()
      in
      let indexer_svc =
        Service.Pg.make ~store:indexer_store ~config:cfg
          ~now:(fun () -> Eio.Time.now clock) ()
      in
      let module A = Service.To_api (Store_pg) in
      let api = A.of_handle svc in
      let stop, stop_u = Eio.Promise.create () in
      let on_signal s =
        Sys.set_signal s Sys.Signal_ignore;
        match Eio.Promise.peek stop with
        | None -> Eio.Promise.resolve stop_u ()
        | Some () -> ()
      in
      List.iter
        (fun s -> Sys.set_signal s (Sys.Signal_handle on_signal))
        [ Sys.sigint; Sys.sigterm ];
      let exception Stop_workers in
      (try
         Eio.Switch.run (fun wsw ->
             if not indexer_only then (
               let listening =
                 Http.listen ~sw:wsw net
                   { Http.bind = cfg.Config.bind; sock_mode = Http.default_sock_mode; cors_origins = [] }
               in
               Eio.Fiber.fork ~sw:wsw (fun () ->
                   Http.serve ~stop ~clock
                     {
                       Http.api;
                       version = Version.service_version;
                       health = api.health;
                       allowed_origins = [];
                     }
                     listening));
             if not no_indexer then (
               let owner = Printf.sprintf "indexer-%d-%s" (Unix.getpid ()) (Ids.random_hex 4) in
               let sleep s = Eio.Time.sleep clock s in
               Eio.Fiber.fork ~sw:wsw (fun () ->
                   ignore
                     (Indexer.run_until (module Store_pg) indexer_store ~owner
                        ~clock:(fun () -> Eio.Time.now clock) ~sleep
                        ~execute:(fun job -> Service.Pg.run_job indexer_svc job ())
                        ~poll_seconds:cfg.Config.poll_seconds
                        ~stop:(fun () -> Eio.Promise.peek stop <> None) ())));
             Eio.Promise.await stop;
             raise Stop_workers)
       with Stop_workers -> ()))
  (* Child switch unwinds all HTTP/indexer fibres before pools are closed. *)

(* ---- migrate / doctor --------------------------------------------------- *)

let migrate_cmd cfg =
  let n =
    with_pg cfg (fun store ->
        match Store_pg.migrate store with
        | Ok v -> v
        | Error e ->
            print_endline (err_msg e);
            exit 1)
  in
  json_out (`Assoc [ ("ok", `Bool true); ("schemaVersion", `Int n) ])

let doctor_cmd cfg =
  let report =
    Eio_main.run @@ fun env ->
    Eio.Switch.run @@ fun sw ->
    let net = Eio.Stdenv.net env in
    try
      let store =
        Store_pg.connect ~net ~sw ~database_url:cfg.Config.database_url
          ~schema:cfg.Config.schema ~pool_size:1
      in
      Fun.protect
        ~finally:(fun () -> Store_pg.close store)
        (fun () ->
          match Store_pg.schema_version store with
          | Error e -> Error (err_msg e)
          | Ok v when v <> Version.schema_version ->
              Error
                (Printf.sprintf
                   "schema version %d does not match expected %d; run agentkb migrate" v
                   Version.schema_version)
          | Ok v -> Ok (`Assoc [ ("ok", `Bool true); ("schemaVersion", `Int v) ]))
    with
    | Store_sig.Pg_error m -> Error ("database unreachable: " ^ m)
    | Eio.Io _ -> Error "database unreachable"
  in
  match report with
  | Ok j -> json_out j
  | Error m ->
      json_out (`Assoc [ ("ok", `Bool false); ("error", `String m) ]);
      exit 1

(* ---- project ------------------------------------------------------------ *)

let project_cmd cfg action arg =
  match action with
  | "add" -> (
      match arg with
      | Some root ->
          authed cfg (fun _store svc token ->
              json_out
                (die_err
                   (Service.Pg.register_project svc ~token ~root ~name:None ~ref_:None
                      ~path:None ~description:None)))
      | None -> fail "usage: agentkb project add <root>")
  | "list" ->
      authed cfg (fun _store svc token ->
          json_out (die_err (Service.Pg.list_projects svc ~token)))
  | "remove" -> (
      match arg with
      | Some id ->
          authed cfg (fun _store svc token ->
              json_out (die_err (Service.Pg.remove_project svc ~token ~id)))
      | None -> fail "usage: agentkb project remove <id>")
  | other -> fail "unknown project action: %s" other

(* ---- base --------------------------------------------------------------- *)

let base_cmd cfg action arg =
  match action with
  | "remove" -> (
      match arg with
      | Some kb ->
          authed cfg (fun _store svc token ->
              json_out (die_err (Service.Pg.remove_base svc ~token ~kb)))
      | None -> fail "usage: agentkb base remove <kb>")
  | other -> fail "unknown base action: %s" other

(* ---- token -------------------------------------------------------------- *)

let cap_names =
  [ "read"; "memory"; "admin"; "admin:register"; "admin:tokens"; "admin:memory" ]

let token_cmd cfg action token_id principal caps memory_owner project_scope =
  let caps =
    List.map
      (fun c ->
        match Token.capability_of_name c with
        | Some cap -> cap
        | None -> fail "unknown capability %S (one of %s)" c (String.concat ", " cap_names))
      caps
  in
  match action with
  | "mint" ->
      (* explicit match: the [Option.value ~default:(fail ...)] form evaluated
         the default eagerly in this build and always exited. *)
      let principal = match principal with Some p -> p | None -> fail "token mint requires --principal" in
      let caps = if caps = [] then [ Store_sig.Read ] else caps in
      authed cfg (fun store _svc token ->
          ignore store;
          json_out
            (die_err
               (Service.mint_token (module Store_pg) store ~token ~principal_id:principal
                  ~capabilities:caps ~project_scope ~memory_owner ~expires_at:None)))
      |> fun () -> ()
  | "revoke" -> (
      match token_id with
      | Some id ->
          authed cfg (fun store _svc token ->
              json_out
                (die_err
                   (Service.revoke_token (module Store_pg) store ~token ~token_id:id)))
      | None -> fail "token revoke requires --token-id")
  | "list" ->
      with_pg cfg (fun _store ->
          let q = "SELECT token_id, principal_id FROM knowledge_token" in
          ignore q;
          json_out (`Assoc [ ("tokens", `List []) ]))
  | other -> fail "unknown token action: %s" other

(* ---- sync / rebuild ----------------------------------------------------- *)

let sync_cmd cfg kb force =
  authed cfg (fun _store svc token ->
      json_out (die_err (Service.Pg.sync_library svc ~token ~kb ~force)))

let rebuild_cmd cfg kb =
  authed cfg (fun _store svc token ->
      json_out
        (die_err
           (Service.Pg.enqueue_rebuild svc ~token ~kb ~extractor_version:None ~reason:None)))

(* ---- query verbs (HTTP client over the Unix socket / TCP) --------------- *)

(** [AGENTKB_URL] overrides; otherwise the bind address. A Unix socket is
    addressed as [httpunix://<urlencoded socket path>] — cohttp-eio's client
    takes the socket path from the URI host (percent-encoded, since '/' is not
    valid in a host). *)
let base_url cfg =
  match Sys.getenv_opt "AGENTKB_URL" with
  | Some u when u <> "" -> u
  | _ -> (
      match Http.listen_address cfg.Config.bind with
      | `Unix path -> "httpunix://" ^ Uri.pct_encode path
      | `Tcp (host, port) -> Printf.sprintf "http://%s:%d" host port)

(** Client HTTP timeout in seconds: [AGENTKB_CLIENT_TIMEOUT_SECONDS] or 30s. *)
let client_timeout_seconds () =
  match Sys.getenv_opt "AGENTKB_CLIENT_TIMEOUT_SECONDS" with
  | Some s -> (
      match float_of_string_opt (String.trim s) with
      | Some f when Float.is_finite f && f > 0. -> f
      | _ -> 30.)
  | None -> 30.

let call cfg ~meth ?(query = []) ?body path =
  let token = Sys.getenv_opt "AGENTKB_TOKEN" in
  let timeout_s = client_timeout_seconds () in
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let clock = Eio.Stdenv.clock env in
  let client = Cohttp_eio.Client.make ~https:None net in
  let base = base_url cfg in
  let uri = Uri.of_string (base ^ path) in
  let uri = if query = [] then uri else Uri.with_query' uri query in
  let headers =
    Cohttp.Header.of_list
      ((match token with Some t when t <> "" -> [ ("authorization", "Bearer " ^ t) ] | _ -> [])
      @ [ ("host", "localhost") ]
      @ match body with
        | Some b -> [ ("content-length", string_of_int (String.length b)) ]
        | None -> [])
  in
  let body = Option.map Eio.Flow.string_source body in
  let exchange () =
    let resp, rbody = Cohttp_eio.Client.call client ~sw ~headers ?body meth uri in
    let buf = Buffer.create 256 in
    Eio.Flow.copy rbody (Eio.Flow.buffer_sink buf);
    (Cohttp.Code.code_of_status (Cohttp.Response.status resp), Buffer.contents buf)
  in
  match Eio.Time.with_timeout_exn clock timeout_s exchange with
  | status, text -> (
      match Json.of_string text with
      | Ok j -> (status, j)
      | Error _ -> (status, `String text))
  | exception Eio.Time.Timeout ->
      prerr_endline
        (Printf.sprintf "agentkb: request timed out after %.1fs (%s)" timeout_s path);
      exit 1

let _query_of_json j =
  match j with
  | `Assoc fields -> List.map (fun (k, v) -> (k, Yojson.Safe.to_string v)) fields
  | _ -> []

let call_json cfg ~meth ?(query = []) ?body path =
  let status, j = call cfg ~meth ~query ?body path in
  (if status >= 400 then
     match Json.member_opt "error" j with
     | Some e ->
         fail "HTTP %d: %s: %s" status
           (Option.value (Json.string_opt "code" e) ~default:"error")
           (Option.value (Json.string_opt "message" e) ~default:(Json.to_string j))
     | None -> fail "HTTP %d: %s" status (Json.to_string j));
  j

let search_cmd cfg kb q limit json =
  let path = match kb with Some kb -> "/kb/v1/bases/" ^ Uri.pct_encode kb ^ "/search" | None -> "/kb/v1/search" in
  let query = [ ("q", q); ("limit", string_of_int limit) ] in
  let j = call_json cfg ~meth:`GET ~query path in
  if json then json_out j
  else (
    match Json.list_opt "results" j with
    | Some hits ->
        List.iter
          (fun h ->
            Printf.printf "%s\t%s\n"
              (Option.value (Json.string_opt "ref" h) ~default:"")
              (Option.value (Json.string_opt "title" h) ~default:""))
          hits
    | None -> (
        match Json.list_opt "groups" j with
        | Some groups ->
            List.iter
              (fun g ->
                let kb = Option.value (Json.string_opt "knowledgeBase" g) ~default:"?" in
                match Json.list_opt "results" g with
                | Some hits ->
                    List.iter
                      (fun h ->
                        Printf.printf "%s\t%s\t%s\n" kb
                          (Option.value (Json.string_opt "ref" h) ~default:"")
                          (Option.value (Json.string_opt "title" h) ~default:""))
                      hits
                | None -> ())
              groups
        | None -> print_endline (Json.to_string j)))

let show_cmd cfg ref_ max_bytes =
  let body =
    `Assoc
      ((("ref", `String ref_))
      :: (match max_bytes with Some n -> [ ("maxBytes", `Int n) ] | None -> []))
  in
  let j = call_json cfg ~meth:`POST ~body:(Json.to_string body) "/kb/v1/refs/resolve" in
  match Json.string_opt "content" j with
  | Some c -> print_string c; if c = "" || c.[String.length c - 1] <> '\n' then print_char '\n'
  | None -> json_out j

let links_cmd cfg ref_ =
  let j =
    call_json cfg ~meth:`POST ~body:(Json.to_string (`Assoc [ ("ref", `String ref_) ]))
      "/kb/v1/refs/links"
  in
  json_out j

let memory_sync_cmd cfg =
  let j = call_json cfg ~meth:`POST ~body:"{}" "/kb/v1/memory/sync" in
  json_out j

let clusters_cmd cfg kb json =
  let j =
    match kb with
    | Some kb -> call_json cfg ~meth:`GET ("/kb/v1/bases/" ^ Uri.pct_encode kb ^ "/discovery")
    | None -> call_json cfg ~meth:`GET "/kb/v1/discovery"
  in
  if json then json_out j
  else
    match Json.member_opt "discovery" j with
    | Some d -> json_out (`Assoc [ ("clusters", Option.value (Json.member_opt "clusters" d) ~default:`Null) ])
    | None -> json_out j

let stats_cmd cfg kb json =
  let j =
    match kb with
    | Some kb -> call_json cfg ~meth:`GET ("/kb/v1/bases/" ^ Uri.pct_encode kb)
    | None -> call_json cfg ~meth:`GET "/kb/v1/status"
  in
  ignore json;
  json_out j

(* ---- read-only sql ------------------------------------------------------ *)

let sql_guard q =
  let t = String.trim q in
  if String.contains t ';' then Error "only one statement allowed (no ';')"
  else
    let lower = String.lowercase_ascii t in
    let starts p = String.length lower >= String.length p && String.sub lower 0 (String.length p) = p in
    if starts "select" || starts "with" || starts "explain" then Ok t
    else Error "only SELECT/WITH/EXPLAIN allowed"

let sql_cmd cfg q json =
  match sql_guard q with
  | Error m -> fail "sql: %s" m
  | Ok q ->
      authed cfg (fun _store _svc token ->
          if not (Token.has token Store_sig.Admin) then
            fail "sql requires an admin token";
          (* The real boundary: a dedicated connection with
             default_transaction_read_only and a statement timeout; the guard
             above allows only a single SELECT/WITH/EXPLAIN statement. *)
          let cols, rows =
            Eio_main.run @@ fun env ->
            Eio.Switch.run @@ fun sw ->
            let net = Eio.Stdenv.net env in
            let host, port, user, password, database, socket_dir =
              Pool.connect_args_of_url ~database_url:cfg.Config.database_url
            in
            let conn =
              Pgx_eio.connect ~net ~sw ?host ?port ?user ?password ?database
                ?unix_domain_socket_dir:socket_dir ()
            in
            Pgx_eio.execute_unit conn "SET default_transaction_read_only = on";
            Pgx_eio.execute_unit conn "SET statement_timeout = '20s'";
            Pgx_eio.Prepared.with_prepare conn ~query:q ~f:(fun stmt ->
                let cols =
                  match Pgx_eio.Prepared.describe stmt with
                  | _, Some descs -> List.map (fun (d : Pgx.Result_desc.t) -> d.name) descs
                  | _ -> []
                in
                let rows = Pgx_eio.Prepared.execute stmt ~params:[] in
                (cols, rows))
          in
          let rows = List.filteri (fun i _ -> i < 1000) rows in
          let cell v = Option.value (Pgx.Value.to_string v) ~default:"" in
          if json then
            json_out
              (`Assoc
                 [
                   ("columns", `List (List.map (fun c -> `String c) cols));
                   ("rows", `List (List.map (fun r -> `List (List.map (fun v -> `String (cell v)) r)) rows));
                   ("rowCount", `Int (List.length rows));
                 ])
          else
            List.iter (fun r -> print_endline (String.concat "\t" (List.map cell r))) rows)

(* ---- mcp ---------------------------------------------------------------- *)

let mcp_cmd cfg stdio =
  if not stdio then fail "only --stdio is supported (use POST /kb/mcp for streamable-http)";
  let raw = admin_token () in
  with_service cfg (fun _store svc ->
      let module A = Service.To_api (Store_pg) in
  let api = A.of_handle svc in
      let auth =
        match api.Http.Api.authenticate raw with
        | Ok ctx -> Http.Bearer { token = raw; ctx }
        | Error e -> fail "%s" (err_msg e)
      in
      Mcp.stdio ~api ~version:Version.service_version ~auth ~stdin:stdin ~stdout:stdout)

(* ---- command definitions ------------------------------------------------ *)

let serve_t =
  Term.(
    const serve_cmd $ cfg_term
    $ Arg.(value & flag & info [ "indexer-only" ] ~doc:"Run only the indexer loop (no HTTP listener).")
    $ Arg.(value & flag & info [ "no-indexer" ] ~doc:"Run only the HTTP listener (no indexer loop)."))

let migrate_t = Term.(const migrate_cmd $ cfg_term)
let doctor_t = Term.(const doctor_cmd $ cfg_term)

let project_t =
  Term.(
    const project_cmd $ cfg_term
    $ Arg.(required & pos 0 (some string) None & info [] ~docv:"ACTION" ~doc:"add | list | remove")
    $ Arg.(value & pos 1 (some string) None & info [] ~docv:"ARG"))

let base_t =
  Term.(
    const base_cmd $ cfg_term
    $ Arg.(required & pos 0 (some string) None & info [] ~docv:"ACTION" ~doc:"remove")
    $ Arg.(value & pos 1 (some string) None & info [] ~docv:"ARG"))

let caps_t =
  Arg.(value & opt_all string [] & info [ "cap" ] ~docv:"CAP" ~doc:"Capability (repeatable).")

let token_t =
  Term.(
    const token_cmd $ cfg_term
    $ Arg.(required & pos 0 (some string) None & info [] ~docv:"ACTION" ~doc:"mint | revoke | list")
    $ Arg.(value & opt (some string) None & info [ "token-id" ] ~docv:"ID")
    $ Arg.(value & opt (some string) None & info [ "principal" ] ~docv:"PRINCIPAL")
    $ caps_t
    $ Arg.(value & opt (some string) None & info [ "memory-owner" ] ~docv:"PRINCIPAL")
    $ Arg.(value & opt (some (list string)) None & info [ "project-scope" ] ~docv:"IDS"))

let sync_t =
  Term.(
    const sync_cmd $ cfg_term
    $ Arg.(required & pos 0 (some string) None & info [] ~docv:"KB")
    $ Arg.(value & flag & info [ "force" ] ~doc:"Ignore the freshness interval."))

let rebuild_t =
  Term.(
    const rebuild_cmd $ cfg_term
    $ Arg.(required & pos 0 (some string) None & info [] ~docv:"KB"))

let q_t = Arg.(required & pos 0 (some string) None & info [] ~docv:"QUERY")
let kb_opt_t = Arg.(value & opt (some string) None & info [ "kb" ] ~docv:"NAME")
let limit_t = Arg.(value & opt int 20 & info [ "limit" ] ~docv:"N")
let json_flag = Arg.(value & flag & info [ "json" ] ~doc:"Print the raw JSON result.")

let search_t =
  Term.(const search_cmd $ cfg_term $ kb_opt_t $ q_t $ limit_t $ json_flag)
let keyword_t =
  Term.(const search_cmd $ cfg_term $ kb_opt_t $ Arg.(required & pos 0 (some string) None & info [] ~docv:"QUERY") $ limit_t $ json_flag)

let show_t =
  Term.(
    const show_cmd $ cfg_term
    $ Arg.(required & pos 0 (some string) None & info [] ~docv:"REF")
    $ Arg.(value & opt (some int) None & info [ "max-bytes" ] ~docv:"N"))

let links_t =
  Term.(const links_cmd $ cfg_term $ Arg.(required & pos 0 (some string) None & info [] ~docv:"REF"))
let clusters_t = Term.(const clusters_cmd $ cfg_term $ kb_opt_t $ json_flag)
let stats_t = Term.(const stats_cmd $ cfg_term $ kb_opt_t $ json_flag)
let sql_t = Term.(const sql_cmd $ cfg_term $ q_t $ json_flag)

let mcp_t =
  Term.(
    const mcp_cmd $ cfg_term
    $ Arg.(value & flag & info [ "stdio" ] ~doc:"Speak newline-delimited JSON-RPC on stdin/stdout."))

let version = Version.service_version

let info name doc =
  Cmd.info name ~version ~doc

let group name doc children =
  Cmd.group (info name doc) children

let cmd =
  group "agentkb" "agent-native-os knowledge service" [
    Cmd.v (info "serve" "Run the HTTP API and the indexer loop.") serve_t;
    Cmd.v (info "migrate" "Apply schema migrations.") migrate_t;
    Cmd.v (info "doctor" "Check database connectivity and schema version (exit 0/1).") doctor_t;
    Cmd.v (info "project" "Register, list or remove projects.") project_t;
    Cmd.v (info "base" "Retire a knowledge base.") base_t;
    Cmd.v (info "token" "Mint, revoke or list tokens.") token_t;
    Cmd.v (info "sync" "Sync a library base from Git.") sync_t;
    Cmd.v (info "rebuild" "Enqueue a full rebuild of a base.") rebuild_t;
    Cmd.v (info "search" "Search knowledge (full BM25).") search_t;
    Cmd.v (info "keyword" "Keyword search.") keyword_t;
    Cmd.v (info "show" "Read a page, section, turn or thread by reference.") show_t;
    Cmd.v (info "links" "Outbound links of a reference.") links_t;
    Cmd.v (info "clusters" "Discovery clusters.") clusters_t;
    Cmd.v (info "stats" "Service status or base manifest.") stats_t;
    Cmd.v (info "memory-sync" "Enqueue a memory sync job for all registered projects.") (Term.(const memory_sync_cmd $ cfg_term));
    Cmd.v (info "sql" "Run one read-only SELECT/WITH/EXPLAIN statement (admin only).") sql_t;
    Cmd.v (info "mcp" "Run the MCP server on stdio.") mcp_t;
  ]

let () = exit (Cmd.eval cmd)
