(** Pure cell list, status, and destroy contracts. *)

let list_keys = [ "id"; "tier"; "status"; "created_at"; "index"; "port_base"; "display_base" ]
let list_row cell = `Assoc (List.map (fun k -> (k, match Json_util.member k cell with Some v -> v | None -> `Null)) list_keys)
let list_response ~rows = `Assoc [ ("cells", `List rows) ]
let status_state ~status ~audit_verified ~mirror_lag ~any_live ~memory_pressure ~oom_kill ~shared_budget_ok =
  if audit_verified = Some false || mirror_lag > 1000 then "QUARANTINED" else if status = "active" && (not any_live || memory_pressure > 25 || oom_kill > 0 || not shared_budget_ok) then "DEGRADED" else status
let status_live ~dsh_pid ~prosody_pid ~msgboard_pid = `Assoc [ ("dsh_pid", match dsh_pid with Some i -> `Int i | None -> `Null); ("prosody_pid", match prosody_pid with Some i -> `Int i | None -> `Null); ("msgboard_pid", match msgboard_pid with Some i -> `Int i | None -> `Null) ]
let status_response ~cell_id ~state ~live ~tier ~mirror_integrity ~isolation_caveat ~isolation ~cgroup ~health ~ports ~xmpp_domain ~budget = `Assoc [ ("cell_id", `String cell_id); ("state", `String state); ("live", live); ("tier", `String tier); ("mirror_integrity", `String mirror_integrity); ("isolation_caveat", match isolation_caveat with Some v -> v | None -> `Null); ("isolation", match isolation with Some v -> v | None -> `Null); ("cgroup", match cgroup with Some v -> v | None -> `Null); ("health", health); ("ports", ports); ("xmpp_domain", `String xmpp_domain); ("budget", budget) ]
let destroy_error ~cell_id = Json_util.error "confirm_required" (Printf.sprintf "destroy needs --confirm %s (or --json --yes)" cell_id)
let destroy_response ~cell_id = `Assoc [ ("ok", `Bool true); ("destroyed", `String cell_id); ("evidence_kept", `Bool true) ]
let archive_path ~runtime ~cell_id ~chain_name = Filename.concat (Filename.concat runtime "audit/archive") (Printf.sprintf "cell-%s-%s" cell_id chain_name)
let pid_scan_pattern = "*.pid"
let stop_signal = 15
let mirror_lag_quarantine = 1000
let memory_degraded = 25
let oom_degraded = 0
let status_watch_default = 2.0
let destroy_confirm_code = 2
let destroy_keeps_evidence = true
