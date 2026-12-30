(** Pure cell status live/budget composition contracts. *)

let live_pids ~dsh_pid ~prosody_pid = `Assoc [ ("dsh_pid", match dsh_pid with Some p -> `Int p | None -> `Null); ("prosody_pid", match prosody_pid with Some p -> `Int p | None -> `Null); ("msgboard_pid", `Null) ]

let any_live ~dsh_pid ~prosody_pid = (match dsh_pid with Some _ -> true | None -> false) || (match prosody_pid with Some _ -> true | None -> false)

let status_fields ~cell_id ~state ~live ~tier ~mirror_integrity ~isolation_caveat ~isolation ~cgroup ~health ~ports ~xmpp_domain ~budget =
  `Assoc
    [
      ("cell_id", `String cell_id); ("state", `String state); ("live", live); ("tier", `String tier);
      ("mirror_integrity", `String mirror_integrity); ("isolation_caveat", match isolation_caveat with Some v -> v | None -> `Null);
      ("isolation", match isolation with Some v -> v | None -> `Null); ("cgroup", match cgroup with Some v -> v | None -> `Null);
      ("health", health); ("ports", ports); ("xmpp_domain", `String xmpp_domain); ("budget", budget);
    ]

let status_output = status_fields
let status_state ~stored ~audit_failed ~mirror_lag ~active_live ~memory_pressure ~oom_kill ~shared_ok =
  if audit_failed || mirror_lag > 1000 then "QUARANTINED"
  else if stored = "active" && ((not active_live) || memory_pressure > 25.0 || oom_kill > 0 || not shared_ok) then "DEGRADED"
  else stored

let watch_interval value = match float_of_string_opt value with Some f when f > 0.0 -> f | _ -> 2.0
let status_watch_continues = true
