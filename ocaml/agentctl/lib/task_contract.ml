(** Pure systemd task supervisor status and signal contracts. *)

let running_status = function "running" | "starting" -> true | _ -> false
let should_exit status = not (running_status status)
let sleep_interval = 1.0
let termination_signals = [ Sys.sigterm; Sys.sigint ]
let start_failed rc = rc <> 0
let task_exit_ok = 0
let task_exit_on_failure rc = rc
let status_after_poll ~status = if running_status status then None else Some 0
let service_unit_name ~session = "agentos-task@" ^ session ^ ".service"
