(** P2 bounded process execution for approval prompts. *)

let run ~argv ~env ~timeout =
  if timeout <= 0.0 then None
  else
    let pid = match argv with [] -> 127 | _ :: _ -> Comms_service.run_command ~argv ~env in
    if pid = 127 then None else Some pid

let prompt_result ~returncode = if returncode = 0 then Some true else if returncode = 1 then Some false else None
