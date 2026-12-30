(** Pure session stop/destroy contract helpers. *)

let stop_foreign_message ~session ~foreign = Printf.sprintf "session %s: could not signal %s (owned by another UID; use the service-account controller/root)" session (String.concat ", " foreign)
let stop_success_message ~session = Printf.sprintf "session %s stopped" session
let destroy_message ~session = Printf.sprintf "session %s destroyed" session
let stop_exit ~foreign = if foreign then 1 else 0
let stopped_fields ~stopped_at = `Assoc [ ("status", `String "stopped"); ("stopped_at", `String stopped_at) ]
let destroy_event ~session ~archived = Session_audit_events.session_destroyed ~session ~archived_audit:archived
let stop_event ~pids = Session_audit_events.session_stopped ~pids
let destroy_should_archive ~audit_exists = audit_exists
let destroy_exit = 0
