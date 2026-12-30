(** P2 cell start tier-2 access precheck. *)

let access_error ~cell_id ~verb ~uid ~missing =
  Tier2_access_contract.access_error ~cell_id ~verb ~uid ~missing

let precheck_verb ~verb ~cell_id ~cell =
  let tier = Json_util.string_default "tier" cell "same-uid" in
  let uid = Unix.geteuid () in
  if tier <> "service-account" || uid = 0 then None
  else
    let dir = match Json_util.string_default "path" cell "" with p when p <> "" -> p | _ -> State_store.cell_dir "" cell_id in
    let owner = try Some (Unix.stat dir).st_uid with _ -> None in
    let sudoers_path = Tier2_access_contract.sudoers_path ~cell_id in
    let sudoers_exists = Sys.file_exists sudoers_path in
    let sudoers_readable = sudoers_exists && (try Unix.access sudoers_path [ Unix.R_OK ]; true with _ -> false) in
    let access = Tier2_access_contract.controller_access ~tier ~uid ~cell_dir:dir ~owner ~sudoers_exists ~sudoers_readable in
    if Tier2_access_contract.access_ok ~controller_access:access then None
    else Some (Tier2_access_contract.access_gate_error ~cell_id ~verb ~uid ~missing:(List.map (function `String s -> s | _ -> "") (Tier2_access_contract.missing ~controller_access:access)))


let precheck ~cell_id ~cell = precheck_verb ~verb:"start" ~cell_id ~cell
