(** P2 cell start tier-2 access precheck. *)

let access_error ~cell_id ~verb ~uid ~missing =
  Tier2_access_contract.access_error ~cell_id ~verb ~uid ~missing

let precheck_verb ~verb ~cell_id ~cell =
  let tier = Json_util.string_default "tier" cell "same-uid" in
  let uid = Unix.geteuid () in
  if tier <> "service-account" || uid = 0 then None
  else
    let owner = try Some (Unix.stat cell_id).st_uid with _ -> None in
    let dir = State_store.cell_dir "" cell_id in
    let sudoers = Sys.file_exists (Tier2_access_contract.sudoers_path ~cell_id) in
    let access = Tier2_access_contract.controller_access ~tier ~uid ~cell_dir:dir ~owner ~sudoers_exists:sudoers ~sudoers_readable:sudoers in
    if Tier2_access_contract.access_ok ~controller_access:access then None
    else Some (Tier2_access_contract.access_gate_error ~cell_id ~verb ~uid ~missing:(List.map (function `String s -> s | _ -> "") (Tier2_access_contract.missing ~controller_access:access)))


let precheck ~cell_id ~cell = precheck_verb ~verb:"start" ~cell_id ~cell
