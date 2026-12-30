(** Pure session stop/destroy state contracts. *)

let stop_status ~foreign = if foreign = [] then Ok "stopped" else Ok "stopped"

let stop_foreign_warning ~session_id ~foreign =
  Printf.sprintf "session %s: could not signal %s (owned by another UID; use the service-account controller/root)" session_id (String.concat ", " foreign)

let stop_result ~session_id ~foreign =
  (`Assoc [ ("id", `String session_id); ("status", `String "stopped"); ("foreign", `List (List.map (fun s -> `String s) foreign)) ]), if foreign = [] then 0 else 1

let destroy_result ~session_id ~archived_audit =
  `Assoc [ ("session", `String session_id); ("archived_audit", match archived_audit with Some a -> `String a | None -> `Null) ]

let stopped_data data = match data with `Assoc f -> `Assoc (("status", `String "stopped") :: List.remove_assoc "status" f) | j -> j
