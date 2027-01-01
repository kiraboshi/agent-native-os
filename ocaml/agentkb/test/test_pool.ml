(* Pool and Store_pg concurrency tests against a throwaway PostgreSQL cluster
   (initdb + pg_ctl in a temp directory, like test_live_pg.ml). Every test is
   bounded by an Eio timeout guard so a deadlock fails the test instead of
   hanging the runner. Skips cleanly when PostgreSQL binaries are missing. *)

open Agentkb

let log fmt = Printf.ksprintf (fun s -> prerr_endline ("[test-pool] " ^ s)) fmt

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
    if Sys.file_exists p then (
      if Sys.is_directory p then (
        Array.iter (fun n -> go (Filename.concat p n)) (Sys.readdir p);
        Unix.rmdir p)
      else Sys.remove p)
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
  (try start "pg_textsearch" with Failure _ -> start "");
  run (Filename.concat bin "createdb") [ "-h"; sock; "-p"; string_of_int port; "-U"; "agentkb"; "agentkb" ]

let stop_cluster ~bin ~dir =
  let data = Filename.concat dir "data" in
  if Sys.file_exists (Filename.concat data "postmaster.pid") then (
    let argv =
      [| Filename.concat bin "pg_ctl"; "-D"; data; "-m"; "immediate"; "-w"; "-t"; "30"; "stop" |]
    in
    let pid = Unix.create_process argv.(0) argv Unix.stdin Unix.stdout Unix.stderr in
    ignore (Unix.waitpid [] pid))

let database_url ~dir ~port =
  Printf.sprintf "postgresql://agentkb@/agentkb?host=%s&port=%d" (Filename.concat dir "run") port

let with_guard clock secs label f =
  try Eio.Time.with_timeout_exn clock secs f with
  | Eio.Time.Timeout -> Alcotest.fail ("timeout / deadlock: " ^ label)

let str_of_val (v : Pgx.result) : string = Option.value ~default:"" (Pgx.Value.to_string v)

let one_int (rows : Pgx.row list) : int =
  match rows with
  | [ [ v ] ] -> ( try int_of_string (str_of_val v) with Failure _ -> -1)
  | _ -> -1

let one_str (rows : Pgx.row list) : string =
  match rows with [ [ v ] ] -> str_of_val v | _ -> ""

let close_pool_quietly pool = try Pool.close pool with _ -> ()
let close_store_quietly store = try Store_pg.close store with _ -> ()

(* ---- pool tests -------------------------------------------------------- *)

let t_pool_saturation url =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let net = Eio.Stdenv.net env in
  let pool = Pool.create ~net ~sw ~database_url:url ~size:4 ~statement_timeout:"300s" in
  Fun.protect ~finally:(fun () -> close_pool_quietly pool) (fun () ->
      let worker () =
        Pool.with_conn pool (fun c ->
            ignore (Pgx_eio.execute (Pool.conn c) "SELECT pg_sleep(0.05)"))
      in
      with_guard clock 4.0 "16 concurrent borrowers on capacity-4 pool" (fun () ->
          let thunks = List.init 16 (fun _ -> worker) in
          Eio.Fiber.all thunks |> ignore);
      for _ = 1 to 20 do
        Pool.with_conn pool (fun c -> ignore (Pgx_eio.execute (Pool.conn c) "SELECT 1"))
      done)

let t_pool_cancel_waiters url =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let net = Eio.Stdenv.net env in
  let pool = Pool.create ~net ~sw ~database_url:url ~size:2 ~statement_timeout:"300s" in
  Fun.protect ~finally:(fun () -> close_pool_quietly pool) (fun () ->
      let c1 = Pool.checkout pool in
      let c2 = Pool.checkout pool in
      let errors = ref [] in
      let one_waiter () =
        try
          ignore (Eio.Time.with_timeout_exn clock 0.05 (fun () -> Pool.with_conn pool (fun _ -> ())));
          errors := "unexpected acquire succeeded while pool full" :: !errors
        with
        | Eio.Time.Timeout -> ()
        | exn -> errors := Printexc.to_string exn :: !errors
      in
      with_guard clock 5.0 "cancelled pool waiters unwound" (fun () ->
          let thunks = List.init 6 (fun _ -> one_waiter) in
          Eio.Fiber.all thunks |> ignore);
      if !errors <> [] then
        Alcotest.fail ("pool mutex poisoned / errors on waiter cancellation: " ^ String.concat "; " !errors);
      Pool.checkin pool c1;
      Pool.checkin pool c2;
      for _ = 1 to 10 do
        Pool.with_conn pool (fun _ -> ())
      done)

let t_pool_kill_closes_backend url =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let net = Eio.Stdenv.net env in
  let pool = Pool.create ~net ~sw ~database_url:url ~size:1 ~statement_timeout:"300s" in
  Fun.protect ~finally:(fun () -> close_pool_quietly pool) (fun () ->
      let c = Pool.checkout pool in
      let pid = one_str (Pgx_eio.execute (Pool.conn c) "SELECT pg_backend_pid()::text") in
      Alcotest.(check bool) "got backend pid" true (pid <> "");
      Pool.kill pool c;
      Pool.checkin pool c;
      let deadline = Eio.Time.now clock +. 3.0 in
      let rec wait_gone () =
        let alive =
          Pool.with_conn pool (fun pc ->
              one_int
                (Pgx_eio.execute (Pool.conn pc)
                   (Printf.sprintf "SELECT count(*) FROM pg_stat_activity WHERE pid = %s" pid)))
        in
        if alive = 0 then ()
        else if Eio.Time.now clock > deadline then
          Alcotest.fail (Printf.sprintf "killed connection backend pid %s still open after 3s (socket leak)" pid)
        else (
          Eio.Time.sleep clock 0.05;
          wait_gone ())
      in
      with_guard clock 5.0 "killed backend closed" wait_gone)

let t_pool_statement_timeout_init_failure url =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let net = Eio.Stdenv.net env in
  let pool = Pool.create ~net ~sw ~database_url:url ~size:2 ~statement_timeout:"definitely-not-an-interval" in
  Fun.protect ~finally:(fun () -> close_pool_quietly pool) (fun () ->
      let failed_attempts = ref 0 in
      with_guard clock 4.0 "3 pool init failures must not leak capacity slots" (fun () ->
          for _ = 1 to 3 do
            (try
               ignore (Pool.with_conn pool (fun _ -> ()))
             with
            | Pgx.PostgreSQL_Error _ | Store_sig.Pg_error _ -> incr failed_attempts);
          done);
      Alcotest.(check int) "3 failures released all slots" 3 !failed_attempts)

let t_pool_close_idempotent url =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let pool = Pool.create ~net ~sw ~database_url:url ~size:2 ~statement_timeout:"300s" in
  Pool.with_conn pool (fun _ -> ());
  Pool.close pool;
  Pool.close pool;
  (try
     Pool.with_conn pool (fun _ -> ());
     Alcotest.fail "with_conn after close must fail"
   with
  | Failure _ -> ()
  | Eio.Io _ -> ())

(* ---- store transaction tests ------------------------------------------- *)

let t_store_tx_isolation url =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let net = Eio.Stdenv.net env in
  let schema = "agentkb_tx_iso" in
  let store = Store_pg.connect ~net ~sw ~database_url:url ~schema ~pool_size:4 in
  Fun.protect
    ~finally:(fun () ->
      (try ignore (Store_pg.exec store "DROP TABLE IF EXISTS tx_iso_probe") with _ -> ());
      close_store_quietly store)
    (fun () ->
      (match Store_pg.migrate store with
      | Ok _ -> ()
      | Error e -> Alcotest.fail ("migrate failed: " ^ e.Err.message));
      ignore (Store_pg.exec store "DROP TABLE IF EXISTS tx_iso_probe");
      ignore (Store_pg.exec store "CREATE TABLE tx_iso_probe (v text)");
      let a_p, a_u = Eio.Promise.create () in
      let b_done, b_u = Eio.Promise.create () in
      let pid_a = ref "" and pid_b = ref "" and count_seen = ref (-1) in
      with_guard clock 8.0 "concurrent transaction isolation" (fun () ->
          Eio.Fiber.both
            (fun () ->
              match
                Store_pg.with_tx store (fun tx ->
                    pid_a := one_str (Store_pg.exec tx "SELECT pg_backend_pid()::text");
                    ignore (Store_pg.exec tx "INSERT INTO tx_iso_probe (v) VALUES ('uncommitted-a')");
                    Eio.Promise.resolve a_u ();
                    Eio.Promise.await b_done;
                    Ok ())
              with
              | Ok () -> ()
              | Error e -> Alcotest.fail ("tx A failed: " ^ e.Err.message))
            (fun () ->
              Eio.Promise.await a_p;
              Fun.protect
                ~finally:(fun () -> Eio.Promise.resolve b_u ())
                (fun () ->
                  count_seen := one_int (Store_pg.exec store "SELECT count(*) FROM tx_iso_probe");
                  match
                    Store_pg.with_tx store (fun txb ->
                        pid_b := one_str (Store_pg.exec txb "SELECT pg_backend_pid()::text");
                        Ok ())
                  with
                  | Ok () -> ()
                  | Error e -> Alcotest.fail ("tx B failed: " ^ e.Err.message))));
      if !pid_b = "" || !pid_b = !pid_a then
        Alcotest.fail (Printf.sprintf "fiber B ran on fiber A's transaction connection (pid_a=%s pid_b=%s)" !pid_a !pid_b);
      Alcotest.(check int) "other fiber cannot see uncommitted row" 0 !count_seen)

let t_store_tx_cancel_no_leak url =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let net = Eio.Stdenv.net env in
  let store = Store_pg.connect ~net ~sw ~database_url:url ~schema:"agentkb_tx_cancel" ~pool_size:2 in
  Fun.protect ~finally:(fun () -> close_store_quietly store) (fun () ->
      (* Warm one pooled connection. *)
      ignore (Store_pg.exec store "SELECT 1");
      let count_sql =
        "SELECT count(*) FROM pg_stat_activity WHERE datname = current_database() AND backend_type = 'client backend' AND pid <> pg_backend_pid()"
      in
      let base_other = one_int (Store_pg.exec store count_sql) in
      with_guard clock 12.0 "cancelled transactions and subsequent queries" (fun () ->
          for _ = 1 to 2 do
            (try
               ignore
                (Eio.Time.with_timeout_exn clock 0.05 (fun () ->
                      Store_pg.with_tx store (fun tx ->
                          ignore (Store_pg.exec tx "SELECT pg_sleep(0.4)");
                          Ok ())))
             with Eio.Time.Timeout -> ())
          done;
          for _ = 1 to 10 do
            match Store_pg.with_tx store (fun tx -> ignore (Store_pg.exec tx "SELECT 1"); Ok ()) with
            | Ok () -> ()
            | Error e -> Alcotest.fail ("post-timeout tx failed: " ^ e.Err.message)
          done);
      let deadline = Eio.Time.now clock +. 3.0 in
      let rec poll () =
        let now_other = one_int (Store_pg.exec store count_sql) in
        if now_other <= base_other then ()
        else if Eio.Time.now clock > deadline then
          Alcotest.fail
            (Printf.sprintf "cancelled tx connections leaked (%d other client backends still open, baseline %d)" now_other base_other)
        else (
          Eio.Time.sleep clock 0.05;
          poll ())
      in
      poll ())

let () =
  match (pg_bin "initdb", pg_bin "pg_ctl") with
  | Some initdb, Some pg_ctl ->
      let bin = Filename.dirname initdb in
      ignore pg_ctl;
      if not (Sys.file_exists (Filename.concat bin "postgres")) then (
        log "skipping: no postgres binary next to initdb";
        exit 0);
      let dir =
        Filename.concat (Filename.get_temp_dir_name ()) (Printf.sprintf "agentkb-pool-pg-%d" (Unix.getpid ()))
      in
      let port = free_port () in
      (try init_cluster ~bin ~dir ~port with
      | e ->
          log "skipping: could not start throwaway cluster: %s" (Printexc.to_string e);
          rm_rf dir;
          exit 0);
      let url = database_url ~dir ~port in
      let exit_code =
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
            (try
               Alcotest.run "pool and transaction concurrency"
                 [
                   ( "pool",
                     [
                       Alcotest.test_case ">capacity concurrent borrowers do not deadlock" `Quick (fun () -> t_pool_saturation url);
                       Alcotest.test_case "cancelled waiters leave pool usable" `Quick (fun () -> t_pool_cancel_waiters url);
                       Alcotest.test_case "kill+checkin closes backend connection" `Quick (fun () -> t_pool_kill_closes_backend url);
                       Alcotest.test_case "statement_timeout init failure releases slot" `Quick (fun () -> t_pool_statement_timeout_init_failure url);
                       Alcotest.test_case "close is idempotent and rejects new users" `Quick (fun () -> t_pool_close_idempotent url);
                     ] );
                   ( "store_pg",
                     [
                       Alcotest.test_case "concurrent with_tx isolates connections and rows" `Quick (fun () -> t_store_tx_isolation url);
                       Alcotest.test_case "cancelled tx releases connection without leaking backend" `Quick (fun () -> t_store_tx_cancel_no_leak url);
                     ] );
                 ]
             with _ -> rc := 1);
            !rc)
      in
      exit exit_code
  | _ ->
      log "skipping: initdb/pg_ctl not found (set AGENTKB_PG_BIN or PATH)";
      exit 0
