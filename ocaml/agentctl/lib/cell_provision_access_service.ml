(** P2 tier-2 controller access fields for provision --check. *)

let access_fields ~cell_id ~cell =
  let tier = Json_util.string_default "tier" cell "same-uid" in
  let uid = Unix.geteuid () in
  if tier <> "service-account" || uid = 0 then []
  else
    let dir = match Json_util.string_default "path" cell "" with p when p <> "" -> p | _ -> State_store.cell_dir "" cell_id in
    let owner = try Some (Unix.stat dir).st_uid with _ -> None in
    let sudoers_path = Tier2_access_contract.sudoers_path ~cell_id in
    let exists = Sys.file_exists sudoers_path in
    let readable = exists && (try Unix.access sudoers_path [ Unix.R_OK ]; true with _ -> false) in
    let access = Tier2_access_contract.controller_access ~tier ~uid ~cell_dir:dir ~owner ~sudoers_exists:exists ~sudoers_readable:readable in
    let sudo_nsenter_ok = Cell_tier2_probe_service.sudo_enter_ok ~cell_id in
    let fields = Tier2_access_contract.provision_check_access ~cell_id ~tier ~uid ~controller_access:access ~sudo_nsenter_ok in
    fields
