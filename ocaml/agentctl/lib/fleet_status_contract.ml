(** Pure fleet status contracts. *)

let status_state ~status ~audit_verified ~mirror_lag ~memory_pressure ~oom_kill = if audit_verified = Some false || mirror_lag > 1000 then "QUARANTINED" else if status = "active" && (memory_pressure > 25 || oom_kill > 0) then "DEGRADED" else status
let cell_entry ~cell_id ~status ~tier ~mirror_integrity ~health ~shared_budget = `Assoc [ ("id", `String cell_id); ("status", `String status); ("tier", `String tier); ("mirror_integrity", `String mirror_integrity); ("health", health); ("shared_budget", match shared_budget with Some v -> v | None -> `Null) ]
let response ~cells = `Assoc [ ("cells", `List cells); ("count", `Int (List.length cells)) ]
let fleet_watch_default_interval = 2.0
let fleet_watch_interrupt_exit = 0
let fleet_ok_exit = 0
let fleet_quarantine_status = "QUARANTINED"
let fleet_degraded_status = "DEGRADED"
let fleet_active_status = "active"
let fleet_mirror_lag_threshold = 1000
let fleet_pressure_threshold = 25
let fleet_oom_threshold = 0
let fleet_entry_keys = [ "id"; "status"; "tier"; "mirror_integrity"; "health"; "shared_budget" ]
let fleet_response_keys = [ "cells"; "count" ]
let fleet_count_key = "count"
let fleet_cells_key = "cells"
let fleet_id_key = "id"
let fleet_status_key = "status"
let fleet_tier_key = "tier"
let fleet_mirror_integrity_key = "mirror_integrity"
let fleet_health_key = "health"
let fleet_shared_budget_key = "shared_budget"
