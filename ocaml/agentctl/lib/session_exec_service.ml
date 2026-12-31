(** P2 session exec: run one command in a session's identity, sandbox and netns. *)

let runtime root = Paths.runtime_of_root root

let read_all fd =
  let buf = Buffer.create 1024 in
  let tmp = Bytes.create 4096 in
  let rec loop () = let n = Unix.read fd tmp 0 4096 in if n = 0 then Buffer.contents buf else (Buffer.add_subbytes buf tmp 0 n; loop ()) in
  loop ()

let run ~root ~sid ~cmd ~timeout =
  match State_store.read_session (runtime root) sid with
  | Error e -> Error e
  | Ok (_, data) ->
      if Json_util.string_default "status" data "" <> "running" then Error (Exec_command.not_running_error ~session:sid ~status:(Json_util.string_default "status" data ""))
      else (
        match Task_exec.exec_command cmd with
        | Error e -> Error e
        | Ok cmd ->
            let env = Session_start_service.base_env (runtime root) sid data in
            let env = List.map (fun (k, v) -> (k, v)) env in
            let full = Session_isolation_service.wrap ~session_dir:(State_store.session_dir (runtime root) sid) ~data ~cmd in
            ignore (Audit_store.append_session_detail root sid ~event:"session.exec"(`Assoc [ ("cmd", `List (List.map (fun c -> `String c) cmd)); ("sandbox", `Bool (Json_util.bool_default "sandbox" data false)); ("network_mode", `String (Json_util.string_default "network_mode" data "host")) ]));
            let argv = Array.of_list full in
            let devnull = Unix.openfile "/dev/null" [ Unix.O_RDONLY ] 0 in
            let out_r, out_w = Unix.pipe () in
            let err_r, err_w = Unix.pipe () in
            let pid = Unix.create_process_env argv.(0) argv (Array.of_list (List.map (fun (k, v) -> k ^ "=" ^ v) env)) devnull out_w err_w in
            (try Unix.close out_w with _ -> ()); (try Unix.close err_w with _ -> ()); (try Unix.close devnull with _ -> ());
            let deadline = Unix.gettimeofday () +. timeout in
            let rec wait () = match Unix.waitpid [ Unix.WNOHANG ] pid with
              | 0, _ -> if Unix.gettimeofday () >= deadline then ((try Unix.kill pid Sys.sigkill with _ -> ()); ignore (Unix.waitpid [] pid); 124) else (Unix.sleepf 0.05; wait ())
              | _, Unix.WEXITED rc -> rc
              | _, _ -> 1
            in
            let rc = wait () in
            let out = read_all out_r in
            let err = read_all err_r in
            (try Unix.close out_r with _ -> ()); (try Unix.close err_r with _ -> ());
            let err = if rc = 124 then err ^ Exec_command.timeout_stderr ~timeout:(string_of_float timeout) else err in
            Ok (Task_exec.exec_response ~session:sid ~exit:rc ~stdout:out ~stderr:err ~sandbox:(Json_util.bool_default "sandbox" data false) ~network_mode:(Json_util.string_default "network_mode" data "host")))
