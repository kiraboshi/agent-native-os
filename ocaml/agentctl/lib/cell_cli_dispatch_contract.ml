(** Pure cell CLI dispatch and subcommand contracts. *)

let comms_subcommands = [ "start"; "stop"; "status"; "register"; "snapshot"; "audit"; "shared-vhost" ]
let dsh_subcommands = [ "init"; "start"; "stop"; "prompt"; "session" ]
let actions = [ "create"; "list"; "show"; "status"; "destroy"; "gc"; "init-spec"; "comms"; "dsh"; "exec"; "bootstrap"; "provision"; "audit"; "mirror"; "bridge"; "quota"; "evidence"; "start"; "stop"; "snapshot"; "clone"; "reprovision"; "fleet"; "doctor" ]
let action_known action = List.mem action actions
let comms_error = "agentctl cell comms: start|stop|status|register|snapshot|audit|shared-vhost"
let dsh_error = "agentctl cell dsh: init|start|stop|prompt|session"
let unknown_action_error action = Printf.sprintf "agentctl cell: unknown action %s" action
let dispatch_sub ~action ~sub =
  if action = "comms" then (if List.mem sub comms_subcommands then Ok sub else Error comms_error)
  else if action = "dsh" then (if List.mem sub dsh_subcommands then Ok sub else Error dsh_error)
  else if action_known action then Ok action
  else Error (unknown_action_error action)
let is_action action = action_known action
let requires_sub action = action = "comms" || action = "dsh"
let all_actions = actions
