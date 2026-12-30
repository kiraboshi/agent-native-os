(** Pure provision, reprovision, and fleet-view contracts. *)

let provision_action ~check ~apply ~uninstall =
  if uninstall then "uninstall"
  else if apply then "apply"
  else if check then "check"
  else "check"

let provision_result ~cell_id ~action ~rc ~stdout ~stderr =
  `Assoc
    [
      ("cell", `String cell_id);
      ((if action = "check" then "check" else "applied"), `Bool (rc = 0));
      ("rc", `Int rc);
      ("stdout", `String stdout);
      ("stderr", `String stderr);
    ]

let provisioned_status ~current ~rc = if rc = 0 && current = "created" then "provisioned" else current

let reprovision_response ~cell_id = `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("reprovisioned", `Bool true) ]

let fleet_row ~(cell : Yojson.Safe.t) ~health =
  let cid = Json_util.string_default "id" cell "" in
  let status = Json_util.string_default "status" cell "" in
  let lag = Json_util.int_default "mirror_lag" health 0 in
  let verified = match Json_util.member "audit" cell with Some a -> Json_util.bool_default "verified" a true | None -> true in
  let state =
    if (not verified) || lag > 1000 then "QUARANTINED"
    else if status = "active" && (Float.compare (match Json_util.member "memory_pressure_avg10" health with Some (`Float f) -> f | _ -> 0.0) 25.0 > 0 || Json_util.int_default "oom_kill" health 0 > 0) then "DEGRADED"
    else status
  in
  `Assoc
    [
      ("id", `String cid);
      ("status", `String state);
      ("tier", `String (Json_util.string_default "tier" cell "same-uid"));
      ("mirror_integrity", match Json_util.member "mirror" cell with Some m -> `String (Json_util.string_default "integrity" m "") | None -> `String "");
      ("health", health);
      ("shared_budget", match Json_util.member "shared_budget" health with Some v -> v | None -> `Null);
    ]

let fleet_view rows = `Assoc [ ("cells", `List rows); ("count", `Int (List.length rows)) ]

let provision_script = "scripts/provision-cell.sh"
