(** Pure process termination and wait contracts. *)

let default_timeout = 8.0
let kill_wait_timeout = 3.0
let no_pid_ok = true
let alive_check pid = pid > 0 && Exec.pid_alive pid
let termination_signals = [ Sys.sigterm; Sys.sigkill ]
let wait_success ~alive = not alive
let terminate_exit_ok ~alive = not alive
let signal_name s = if s = Sys.sigterm then "SIGTERM" else if s = Sys.sigkill then "SIGKILL" else "SIGNAL"
let process_label ~name ~pid = Printf.sprintf "%s:%d" name pid
let already_gone ~alive = not alive
let try_killpg_then_kill = true
