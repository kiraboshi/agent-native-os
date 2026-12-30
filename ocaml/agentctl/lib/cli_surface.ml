(** Pure CLI action/sub-action validation shared by compatibility tests. *)

let comms_subs = [ "start"; "stop"; "status"; "register"; "snapshot"; "audit"; "shared-vhost" ]
let dsh_subs = [ "init"; "start"; "stop"; "prompt"; "session" ]
let quota_subs = [ "show"; "reset"; "proxy" ]

let cell_actions =
  [ "create"; "list"; "show"; "status"; "destroy"; "gc"; "init-spec"; "comms"; "dsh";
    "bootstrap"; "provision"; "audit"; "mirror"; "quota"; "evidence"; "start"; "stop";
    "snapshot"; "clone"; "reprovision"; "fleet"; "bridge"; "doctor"; "exec" ]

let valid_cell_action action = List.mem action cell_actions

let validate_sub ~action ~sub =
  match action with
  | "comms" when not (List.mem sub comms_subs) -> Error ("agentctl cell comms: start|stop|status|register|snapshot|audit|shared-vhost")
  | "dsh" when not (List.mem sub dsh_subs) -> Error "agentctl cell dsh: init|start|stop|prompt|session"
  | "quota" when sub <> "" && not (List.mem sub quota_subs) -> Error "agentctl cell quota: show|reset"
  | "audit" when sub <> "" && sub <> "verify" -> Error "agentctl cell audit: verify"
  | "mirror" when sub <> "" && not (List.mem sub [ "status"; "listen" ]) -> Error "agentctl cell mirror: status|listen"
  | "evidence" when sub <> "" && sub <> "collect" -> Error "agentctl cell evidence: collect"
  | "bridge" when sub <> "" && not (List.mem sub Bridge_commands_contract.bridge_subcommands) ->
      Error Bridge_commands_contract.bridge_error
  | _ -> Ok ()

let sub_action ~action ~sub2 =
  match action with "comms" -> Some sub2 | "dsh" -> Some sub2 | _ -> None

let help_text = "agentctl cell: create|list|show|status|destroy|gc|init-spec|comms|dsh|bootstrap|provision|audit|mirror|quota|evidence|start|stop|snapshot|clone|reprovision|fleet|bridge|doctor|exec"
