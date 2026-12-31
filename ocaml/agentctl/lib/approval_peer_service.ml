(** P2 approval peer-credential and display safety helpers. *)

let peer_uid fd = Peercred_stubs.peer_uid fd

let allowed ~server_uid fd =
  match peer_uid fd with Some uid -> Approval_lifecycle.peer_uid_allowed ~peer_uid:uid ~server_uid | None -> false

let check_display ~display ~session_displays =
  if Approval_ui_contract.refuses_agent_display ~display ~session_displays then Error "agentctl: approve ui refuses agent display; run it in the human session (:0)" else Ok ()
