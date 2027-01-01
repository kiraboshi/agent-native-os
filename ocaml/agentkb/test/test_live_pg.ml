(* Live PostgreSQL tests: a throwaway cluster (initdb + pg_ctl in a temp
   directory) and the shared store contract suite (contract.ml) over
   Store_pg. Skips cleanly (exit 0 with a message) when PostgreSQL binaries
   (initdb/pg_ctl) are not available or the server cannot be started.

   Server binaries come from AGENTKB_PG_BIN (a directory holding initdb,
   pg_ctl, postgres) or PATH. The server needs pg_textsearch; when CREATE
   EXTENSION fails the bm25 contract test is reported as skipped and the
   rest still runs.

   database_url: postgresql://agentkb@/agentkb?host=<tmp>/run&port=<free> *)

let log fmt = Printf.ksprintf (fun s -> prerr_endline ("[live-pg] " ^ s)) fmt

let which prog =
  let path = try Sys.getenv "PATH" with Not_found -> "" in
  List.find_map
    (fun dir ->
      let p = Filename.concat dir prog in
      if Sys.file_exists p then Some p else None)
    (String.split_on_char ':' path)

let pg_bin name =
  match Sys.getenv_opt "AGENTKB_PG_BIN" with
  | Some dir when dir <> "" -> Some (Filename.concat dir name)
  | _ -> which name

let run ?(check = true) prog args =
  let argv = Array.of_list (prog :: args) in
  let pid = Unix.create_process prog argv Unix.stdin Unix.stdout Unix.stderr in
  let _, status = Unix.waitpid [] pid in
  if check then
    match status with
    | Unix.WEXITED 0 -> ()
    | Unix.WEXITED n -> failwith (Printf.sprintf "%s %s exited %d" prog (String.concat " " args) n)
    | Unix.WSIGNALED n -> failwith (Printf.sprintf "%s killed by signal %d" prog n)
    | Unix.WSTOPPED n -> failwith (Printf.sprintf "%s stopped by signal %d" prog n)

let run_capture prog args =
  let out = Filename.temp_file "agentkb-pg" ".out" in
  let fd = Unix.openfile out [ Unix.O_RDWR; Unix.O_CREAT; Unix.O_TRUNC ] 0o600 in
  let argv = Array.of_list (prog :: args) in
  let pid = Unix.create_process prog argv Unix.stdin fd fd in
  let _, status = Unix.waitpid [] pid in
  let ic = open_in out in
  let s = really_input_string ic (in_channel_length ic) in
  close_in ic;
  Unix.close fd;
  (try Sys.remove out with _ -> ());
  (s, status)

let free_port () =
  let s = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
  Unix.bind s (Unix.ADDR_INET (Unix.inet_addr_loopback, 0));
  let port = match Unix.getsockname s with Unix.ADDR_INET (_, p) -> p | _ -> 0 in
  Unix.close s;
  port

let rec mkdir_p dir =
  if dir = "" || dir = "/" then ()
  else if Sys.file_exists dir then ()
  else (
    mkdir_p (Filename.dirname dir);
    try Unix.mkdir dir 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ())

let rm_rf dir =
  let rec go p =
    if Sys.is_directory p then (
      Array.iter (fun n -> go (Filename.concat p n)) (Sys.readdir p);
      Unix.rmdir p)
    else Sys.remove p
  in
  try go dir with _ -> ()

let init_cluster ~bin ~dir ~port =
  mkdir_p dir;
  let data = Filename.concat dir "data" in
  let sock = Filename.concat dir "run" in
  mkdir_p sock;
  run (Filename.concat bin "initdb")
    [ "-D"; data; "-U"; "agentkb"; "--auth=trust"; "-E"; "UTF8"; "--no-locale" ];
  let conf = Filename.concat data "postgresql.conf" in
  let oc = open_out_gen [ Open_append; Open_text ] 0o600 conf in
  output_string oc
    (Printf.sprintf
       "\nport = %d\nunix_socket_directories = '%s'\nlisten_addresses = ''\nshared_preload_libraries = 'pg_textsearch'\n"
       port sock);
  close_out oc;
  let start preload =
    run (Filename.concat bin "pg_ctl")
      [ "-D"; data; "-l"; Filename.concat dir "postgres.log"; "-w"; "-t"; "60"; "-o";
        Printf.sprintf "-p %d -k %s -c listen_addresses='' -c shared_preload_libraries='%s'" port sock
          preload;
        "start" ]
  in
  (try start "pg_textsearch"
   with Failure _ ->
     (* pg_textsearch is not installed next to these binaries: the cluster
        still starts for the non-bm25 contract (the bm25 case is skipped). *)
     log "shared_preload_libraries = 'pg_textsearch' failed to start; retrying without it";
     start "");
  run (Filename.concat bin "createdb") [ "-h"; sock; "-p"; string_of_int port; "-U"; "agentkb"; "agentkb" ]

let stop_cluster ~bin ~dir =
  let data = Filename.concat dir "data" in
  if Sys.file_exists (Filename.concat data "postmaster.pid") then
    run_capture (Filename.concat bin "pg_ctl") [ "-D"; data; "-m"; "immediate"; "-w"; "-t"; "30"; "stop" ] |> ignore

let database_url ~dir ~port =
  Printf.sprintf "postgresql://agentkb@/agentkb?host=%s&port=%d" (Filename.concat dir "run") port

let () =
  match (pg_bin "initdb", pg_bin "pg_ctl") with
  | Some initdb, Some pg_ctl ->
      let bin = Filename.dirname initdb in
      ignore pg_ctl;
      if not (Sys.file_exists (Filename.concat bin "postgres")) then (
        log "skipping: no postgres binary next to initdb in %s" bin;
        exit 0);
      let dir =
        Filename.concat (Filename.get_temp_dir_name ()) (Printf.sprintf "agentkb-pg-%d" (Unix.getpid ()))
      in
      let port = free_port () in
      (match init_cluster ~bin ~dir ~port with
      | exception e ->
          log "skipping: could not start a throwaway cluster: %s" (Printexc.to_string e);
          rm_rf dir;
          exit 0
      | () -> ());
      let url = database_url ~dir ~port in
      let exit_code =
        (* Alcotest.run exits via Stdlib.exit by default (skipping Fun.protect),
           so also register an idempotent at_exit cleanup so throwaway clusters
           are always stopped and removed. *)
        let cleaned = ref false in
        let cleanup () =
          if not !cleaned then (
            cleaned := true;
            stop_cluster ~bin ~dir;
            rm_rf dir)
        in
        Stdlib.at_exit cleanup;
        Fun.protect
          ~finally:cleanup
          (fun () ->
            let rc = ref 0 in
            Eio_main.run @@ fun env ->
            Eio.Switch.run @@ fun sw ->
            let net = Eio.Stdenv.net env in
            let with_ext =
              match
                let c = Pgx_eio.connect ~net ~sw ~unix_domain_socket_dir:(Filename.concat dir "run") ~user:"agentkb" ~database:"agentkb" ~port () in
                Fun.protect ~finally:(fun () -> Pgx_eio.close c) (fun () ->
                    try
                      ignore (Pgx_eio.execute ~params:[] c "CREATE EXTENSION IF NOT EXISTS pg_textsearch");
                      true
                    with Pgx.PostgreSQL_Error _ -> false)
              with
              | true -> true
              | false ->
                  log "pg_textsearch extension could not be created; bm25 tests skipped";
                  false
              | exception e ->
                  log "extension setup failed (%s); bm25 tests skipped" (Printexc.to_string e);
                  false
            in
            ignore with_ext;
            (* Each test gets its own schema, so the shared pool never has to
               be closed between tests and no connection holds a lock on the
               schema being dropped. *)
            let next = ref 0 in
            let drop_schema name =
              let c =
                Pgx_eio.connect ~net ~sw ~unix_domain_socket_dir:(Filename.concat dir "run") ~user:"agentkb"
                  ~database:"agentkb" ~port ()
              in
              Fun.protect ~finally:(fun () -> Pgx_eio.close c) (fun () ->
                  ignore (Pgx_eio.execute ~params:[] c (Printf.sprintf "DROP SCHEMA IF EXISTS \"%s\" CASCADE" name)))
            in
            let module H = struct
              include Agentkb.Store_pg

              let close _ = ()

              let fresh () =
                incr next;
                let schema = Printf.sprintf "agentkb_test_%d" !next in
                drop_schema schema;
                let store = Agentkb.Store_pg.connect ~net ~sw ~database_url:url ~schema ~pool_size:2 in
                (match Agentkb.Store_pg.migrate store with
                | Ok _ -> ()
                | Error e -> failwith ("migrate: " ^ Agentkb.Err.code_name e.Agentkb.Err.code ^ ": " ^ e.Agentkb.Err.message));
                store
            end in
            let module Suite = Contract.Suite (H) in
            let cases =
              if with_ext then Suite.cases
              else
                let skipped = ref [] in
                let kept =
                  List.filter
                    (fun (name, _) ->
                      if name = "search bm25" then (
                        skipped := name :: !skipped;
                        false)
                      else true)
                    Suite.tests
                in
                log "skipped (no pg_textsearch): %s" (String.concat ", " !skipped);
                List.map (fun (n, f) -> Alcotest.test_case n `Quick f) kept
            in
            (try Alcotest.run "store contract (live pg)" [ ("store contract", cases) ]
             with _ -> rc := 1);
            !rc)
      in
      exit exit_code
  | _ ->
      log "skipping: initdb/pg_ctl not found (set AGENTKB_PG_BIN or PATH)";
      exit 0
