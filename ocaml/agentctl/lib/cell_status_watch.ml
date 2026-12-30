(** Pure cell status watch and live PID contracts. *)

let live_keys = [ "dsh_pid"; "prosody_pid"; "msgboard_pid" ]
let pid_sources ~cell_dir ~name = if name = "dsh" then [ Filename.concat (Filename.concat cell_dir "run") "dsh.pid" ] else [ Filename.concat (Filename.concat cell_dir "run") (name ^ ".pid"); Filename.concat (Filename.concat (Filename.concat cell_dir "comms") "prosody") "prosody.pid" ]
let live_record ~dsh_pid ~prosody_pid ~msgboard_pid = `Assoc [ ("dsh_pid", match dsh_pid with Some i -> `Int i | None -> `Null); ("prosody_pid", match prosody_pid with Some i -> `Int i | None -> `Null); ("msgboard_pid", match msgboard_pid with Some i -> `Int i | None -> `Null) ]
let any_live ~live = List.exists (fun k -> match Json_util.member k live with Some (`Int _) -> true | _ -> false) live_keys
let status_state ~status ~audit_verified ~mirror_lag ~live ~memory_pressure ~oom_kill ~shared_budget_ok = if audit_verified = Some false || mirror_lag > 1000 then "QUARANTINED" else if status = "active" && (not (any_live ~live) || memory_pressure > 25 || oom_kill > 0 || not shared_budget_ok) then "DEGRADED" else status
let watch_default_interval = 2.0
let watch_clears_flag = true
let status_exit_ok = 0
let status_health_key = "health"
let status_budget_key = "budget"
let status_live_key = "live"
let status_state_key = "state"
let live_pid_signal = 0
let pid_file_suffix = ".pid"
let dsh_pid_source = "run/dsh.pid"
let prosody_pid_source = "comms/prosody/prosody.pid"
let msgboard_pid_source = "run/msgboard.pid"
let watch_interrupt_exit = 0
