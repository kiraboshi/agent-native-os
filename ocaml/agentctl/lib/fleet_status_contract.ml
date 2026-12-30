(** Pure fleet registry and status contracts. *)

let fleet_path runtime = Filename.concat (Filename.concat runtime "cells") "fleet.json"
let empty_fleet = `Assoc [ ("version", `Int 1); ("cells", `Assoc []) ]
let cell_entry ~cell_id ~tier ~domain ~port_base ~display_base ~registered_at =
  `Assoc [ ("id", `String cell_id); ("tier", `String tier); ("domain", `String domain); ("port_base", `Int port_base); ("display_base", `Int display_base); ("registered_at", `String registered_at) ]
let register_entry ~(fleet : Yojson.Safe.t) ~cell_id ~entry =
  let cells = match Json_util.member "cells" fleet with Some (`Assoc f) -> List.remove_assoc cell_id f | _ -> [] in
  let base = match fleet with `Assoc f -> List.remove_assoc "cells" f | _ -> [] in
  `Assoc (("version", `Int 1) :: ("cells", `Assoc ((cell_id, entry) :: cells)) :: List.remove_assoc "version" base)
let status_state ~status ~audit_verified ~mirror_lag ~(memory_pressure_avg10 : int) ~oom_kill =
  if audit_verified = Some false || mirror_lag > 1000 then "QUARANTINED" else if status = "active" && (memory_pressure_avg10 > 25 || oom_kill > 0) then "DEGRADED" else status
let status_row ~cell_id ~status ~tier ~mirror_integrity ~health ~shared_budget =
  `Assoc [ ("id", `String cell_id); ("status", `String status); ("tier", `String tier); ("mirror_integrity", `String mirror_integrity); ("health", health); ("shared_budget", match shared_budget with Some v -> v | None -> `Null) ]
let response ~cells = `Assoc [ ("cells", `List cells); ("count", `Int (List.length cells)) ]
let fleet_version = 1
let tmp_suffix = ".tmp"
let quarantine_mirror_lag_threshold = 1000
let degraded_memory_threshold = 25.0
let degraded_oom_threshold = 0
let register_cell_ids ~fleet = match Json_util.member "cells" fleet with Some (`Assoc f) -> List.map fst f |> List.sort String.compare | _ -> []
