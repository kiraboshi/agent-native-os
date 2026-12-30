(** Pure audit tail command contract helpers. *)

let default_n = 20
let effective_n n = match n with Some n -> n | None -> default_n
let path_for ~central ~host_audit_path ~session_audit_path = if central then host_audit_path else session_audit_path
let tail_if_exists ~path ~n ~agent = if Sys.file_exists path then Audit_commands.tail_lines ~path ~n:(effective_n n) ~agent else []
let tail_exit = 0
let verify_exit ~ok = if ok then 0 else 1
let central_verify = Audit_commands.verify_all
let lines_output lines = List.iter print_endline lines
let agent_matches ~agent ~agent_id ~actor = agent = agent_id || agent = actor
