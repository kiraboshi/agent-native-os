(** Pure bootstrap step-selection and failure contracts. *)

let ordered_steps = [ "quota"; "comms"; "dsh"; "seed"; "register" ]
let parse_only value = match value with None -> None | Some s when String.trim s = "" -> None | Some s -> Some (String.split_on_char ',' s |> List.map String.trim |> List.filter (fun x -> x <> ""))
let wants only step = match only with None -> true | Some xs -> List.mem step xs
let selected_steps only = List.filter (wants only) ordered_steps
let quarantined_error = Json_util.error "quarantined" "cell is QUARANTINED; cannot bootstrap"
let failed_error ~step ~message ~code = Json_util.error code (Printf.sprintf "bootstrap failed at step %s: %s" step message)
let failed_update ~(cell : Yojson.Safe.t) = match cell with `Assoc f -> `Assoc (("status", `String "bootstrap_failed") :: List.remove_assoc "status" f) | _ -> cell
let step_audit_record ~step ~detail = `Assoc (("step", `String step) :: (match detail with `Assoc f -> f | _ -> []))
let failure_audit ~step ~error = `Assoc [ ("step", `String step); ("error", `String error) ]
let active_response ~cell_id = `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("status", `String "active") ]
let online_marker = "cell.online"
let online_timeout_default = 60.0
let online_poll_interval = 2.0
let bootstrap_ok_steps only = match only with None -> [ "comms"; "dsh"; "quota"; "register"; "seed" ] | Some xs -> List.sort String.compare xs
