(** Pure cell start/stop command response contracts. *)

let quarantined = Json_util.error "quarantined" "cell is QUARANTINED; cannot start"
let start_response ~cell_id = `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("status", `String "active") ]
let stop_response ~cell_id = `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("status", `String "stopped") ]
let start_requires_running ~status = status = "QUARANTINED"
let quota_proxy_record ~started ~port ~key_id = `Assoc [ ("started", `Bool started); ("port", `Int port); ("key_id", match key_id with Some k -> `String k | None -> `Null) ]
let active_update ~(cell : Yojson.Safe.t) ~last_activity =
  let lifecycle = match Json_util.member "lifecycle" cell with Some (`Assoc f) -> f | _ -> [] in
  `Assoc ((match cell with `Assoc f -> List.remove_assoc "status" (List.remove_assoc "lifecycle" f) | _ -> []) @ [ ("status", `String "active"); ("lifecycle", `Assoc (("last_activity", `String last_activity) :: List.remove_assoc "last_activity" lifecycle)) ])
let stopped_update ~(cell : Yojson.Safe.t) = match cell with `Assoc f -> `Assoc (("status", `String "stopped") :: List.remove_assoc "status" f) | _ -> cell
let start_order = [ "comms"; "quota"; "dsh" ]
let stop_order = [ "dsh"; "comms"; "quota" ]
