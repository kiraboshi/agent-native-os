(** P2 bounded process execution for approval prompts. *)

let env_array env = Array.of_list (List.map (fun (k, v) -> k ^ "=" ^ v) env)

let run ~argv ~env ~timeout =
  if timeout <= 0.0 || argv = [] then None
  else
    let devnull = Unix.openfile "/dev/null" [ Unix.O_RDONLY ] 0 in
    let pid = Unix.create_process_env (List.hd argv) (Array.of_list argv) (env_array env) devnull Unix.stdout Unix.stderr in
    (try Unix.close devnull with _ -> ());
    let deadline = Unix.gettimeofday () +. timeout in
    let rec wait () =
      match Unix.waitpid [ Unix.WNOHANG ] pid with
      | 0, _ -> if Unix.gettimeofday () >= deadline then ((try Unix.kill pid Sys.sigterm with _ -> ()); ignore (Unix.waitpid [] pid); Some 124) else (Unix.sleepf 0.05; wait ())
      | _, Unix.WEXITED rc -> Some rc
      | _, _ -> Some 1
    in
    wait ()

let prompt_result ~returncode = if returncode = 0 then Some true else if returncode = 1 then Some false else None
