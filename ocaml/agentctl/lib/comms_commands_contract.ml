(** Pure comms command response contracts. *)

let stop_response ~cell_id ~stopped = `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("stopped", `List (List.map (fun p -> `Int p) stopped)) ]
let status_response ~cell_id ~isolated ~prosody_port ~prosody_open ~msgboard_port ~msgboard_open =
  `Assoc
    [
      ("cell", `String cell_id); ("isolated", `Bool isolated);
      ("prosody", `Assoc [ ("port", `Int prosody_port); ("open", `Bool prosody_open) ]);
      ("msgboard", `Assoc [ ("port", `Int msgboard_port); ("open", `Bool msgboard_open) ]);
    ]
let status_health_fields ~health ~error = match health with Some h -> [ ("health", h) ] | None -> (match error with Some e -> [ ("health_error", `String e) ] | None -> [])
let bad_state_error ~status = `Assoc [ ("ok", `Bool false); ("error", `Assoc [ ("code", `String "bad_state"); ("message", `String (Printf.sprintf "cell is %s; cannot start comms" status)) ]) ]
let port_in_use_error ~port = `Assoc [ ("ok", `Bool false); ("error", `Assoc [ ("code", `String "port_in_use"); ("message", `String (Printf.sprintf "port %d already in use" port)) ]) ]
let comms_failed_error message = `Assoc [ ("ok", `Bool false); ("error", `Assoc [ ("code", `String "comms_failed"); ("message", `String message) ]) ]
let start_ok ~cell_id ~c2s ~msgboard = `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("c2s_port", `Int c2s); ("msgboard_port", `Int msgboard) ]
let stopped_status_update ~(cell : Yojson.Safe.t) = match cell with `Assoc f -> `Assoc (("status", `String "stopped") :: List.remove_assoc "status" f) | _ -> cell
let active_status_update ~(cell : Yojson.Safe.t) ~last_activity = match cell with `Assoc f -> let life = match List.assoc_opt "lifecycle" f with Some (`Assoc x) -> x | _ -> [] in `Assoc (("status", `String "active") :: ("lifecycle", `Assoc (("last_activity", `String last_activity) :: List.remove_assoc "last_activity" life)) :: List.remove_assoc "status" (List.remove_assoc "lifecycle" f)) | _ -> cell

let budget_exceeded ~cell_id:_ ~over ~accounts ~accounts_max ~bytes ~bytes_max =
  let msg = Printf.sprintf "shared-vhost budget exceeded (%s): accounts %d/%d, bytes %d/%d" (String.concat ", " over) accounts accounts_max bytes bytes_max in
  `Assoc [ ("ok", `Bool false); ("error", `Assoc [ ("code", `String "budget_exceeded"); ("message", `String msg) ]) ]
