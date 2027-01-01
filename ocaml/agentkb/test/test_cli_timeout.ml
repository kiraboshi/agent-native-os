(* CLI HTTP timeout regression: `agentkb memory-sync` against a server that
   accepts the request and never answers promptly must exit non-zero on a
   client timeout rather than hanging forever. *)

open Agentkb

let with_env overrides =
  let keys = List.map fst overrides in
  let base =
    Array.to_list (Unix.environment ())
    |> List.filter (fun kv ->
           match String.index_opt kv '=' with
           | Some i -> not (List.mem (String.sub kv 0 i) keys)
           | None -> true)
  in
  Array.of_list (base @ List.map (fun (k, v) -> k ^ "=" ^ v) overrides)

let read_file path =
  let ic = open_in path in
  let s = really_input_string ic (in_channel_length ic) in
  close_in ic;
  s

let contains_ci hay needle =
  let h = String.lowercase_ascii hay and n = String.lowercase_ascii needle in
  let lh = String.length h and ln = String.length n in
  let rec go i = i + ln <= lh && (String.sub h i ln = n || go (i + 1)) in
  ln = 0 || go 0

let t_cli_times_out () =
  let out = ref None in
  let dir =
    Eio_main.run @@ fun env ->
    Eio.Switch.run @@ fun sw ->
    let clock = Eio.Stdenv.clock env in
    let net = Eio.Stdenv.net env in
    let dir = Filename.concat (Filename.get_temp_dir_name ()) (Printf.sprintf "agentkb-cli-to-%d" (Unix.getpid ())) in
    (try Unix.mkdir dir 0o700 with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
    let sock = Filename.concat dir "kb.sock" in
    let listening =
      Http.listen ~sw net { Http.bind = sock; sock_mode = 0o600; cors_origins = [] }
    in
    let stop, stop_u = Eio.Promise.create () in
    let callback _conn (req : Cohttp.Request.t) (body : Cohttp_eio.Body.t) =
      let path = Uri.path (Cohttp.Request.uri req) in
      let () =
        let buf = Eio.Buf_read.of_flow ~max_size:1024 body in
        try ignore (Eio.Buf_read.take_all buf) with Eio.Io _ -> ()
      in
      if req.meth = `POST && path = "/kb/v1/memory/sync" then Eio.Time.sleep clock 4.0;
      let headers =
        Cohttp.Header.of_list [ ("content-type", "application/json"); ("connection", "close") ]
      in
      `Response (Cohttp_eio.Server.respond_string ~status:`OK ~headers ~body:"{\"jobId\":1}\n" ())
    in
    let server = Cohttp_eio.Server.make_response_action ~callback () in
    let out_p = Filename.concat dir "out" and err_p = Filename.concat dir "err" in
    let exception Done_server in
    (try
       Eio.Switch.run (fun ssw ->
           Eio.Fiber.fork ~sw:ssw (fun () ->
               Cohttp_eio.Server.run ~max_connections:16 ~stop ~on_error:(fun _ -> ()) listening server);
           let out_fd = Unix.openfile out_p [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC ] 0o600 in
           let err_fd = Unix.openfile err_p [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC ] 0o600 in
           let exe =
             if Sys.file_exists "../bin/main.exe" then "../bin/main.exe"
             else "_build/default/bin/main.exe"
           in
           let env_arr =
             with_env
               [
                 ("AGENTKB_URL", "httpunix://" ^ Uri.pct_encode sock);
                 ("AGENTKB_TOKEN", "test-token");
                 ("AGENTKB_CLIENT_TIMEOUT_SECONDS", "1");
               ]
           in
           let pid =
             Unix.create_process_env exe [| exe; "memory-sync"; "--bind"; sock |] env_arr Unix.stdin out_fd err_fd
           in
           Unix.close out_fd;
           Unix.close err_fd;
           let exited = ref false in
           let status = ref (Unix.WEXITED 0) in
           let deadline = Eio.Time.now clock +. 2.5 in
           while not !exited do
             (match Unix.waitpid [ Unix.WNOHANG ] pid with
             | 0, _ ->
                 if Eio.Time.now clock > deadline then (
                   (try Unix.kill pid Sys.sigkill with Unix.Unix_error _ -> ());
                   (try ignore (Unix.waitpid [] pid) with Unix.Unix_error _ -> ());
                   Eio.Promise.resolve stop_u ();
                   raise Done_server)
                 else Eio.Time.sleep clock 0.05
             | _, st ->
                 exited := true;
                 status := st);
           done;
           let st_code =
             match !status with
             | Unix.WEXITED n -> n
             | Unix.WSIGNALED n -> 128 + n
             | Unix.WSTOPPED n -> 128 + n
           in
           let err_txt = read_file err_p in
           out := Some (st_code, err_txt);
           Eio.Promise.resolve stop_u ();
           raise Done_server)
     with Done_server -> ());
    (dir, sock, out_p, err_p)
  in
  let dir, sock, out_p, err_p = dir in
  (try Sys.remove sock with Sys_error _ -> ());
  (try Sys.remove out_p with Sys_error _ -> ());
  (try Sys.remove err_p with Sys_error _ -> ());
  (try Unix.rmdir dir with Unix.Unix_error _ -> ());
  match !out with
  | None -> Alcotest.fail "agentkb memory-sync CLI hung past its client timeout against an unresponsive server"
  | Some (st_code, err_txt) ->
      Alcotest.(check bool) "exits non-zero on timeout" true (st_code <> 0);
      Alcotest.(check bool)
        ("stderr explains timeout (got: " ^ String.trim err_txt ^ ")") true
        (contains_ci err_txt "timed out" || contains_ci err_txt "timeout")

let () =
  Alcotest.run "agentkb cli timeout"
    [ ("http", [ Alcotest.test_case "memory-sync times out on hung server" `Quick t_cli_times_out ]) ]
