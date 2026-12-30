(** Pure command dispatch rules shared by CLI and API compatibility tests. *)

type action =
  | Create | List | Show | Status | Destroy | Gc | Init_spec
  | Comms of string option | Dsh of string option | Bootstrap | Provision
  | Audit | Mirror | Bridge | Quota | Evidence | Start | Stop | Snapshot
  | Clone | Reprovision | Fleet | Doctor | Exec | Unknown of string

let action_of_string = function
  | "create" -> Create | "list" -> List | "show" -> Show | "status" -> Status
  | "destroy" -> Destroy | "gc" -> Gc | "init-spec" -> Init_spec
  | "comms" -> Comms None | "dsh" -> Dsh None | "bootstrap" -> Bootstrap
  | "provision" -> Provision | "audit" -> Audit | "mirror" -> Mirror
  | "bridge" -> Bridge | "quota" -> Quota | "evidence" -> Evidence
  | "start" -> Start | "stop" -> Stop | "snapshot" -> Snapshot
  | "clone" -> Clone | "reprovision" -> Reprovision | "fleet" -> Fleet
  | "doctor" -> Doctor | "exec" -> Exec | s -> Unknown s

let needs_cell_id = function
  | Status | Show | Start | Stop | Destroy | Bootstrap | Provision | Quota | Dsh _ | Exec -> true
  | _ -> false

let error_envelope code message : Yojson.Safe.t =
  `Assoc [ ("ok", `Bool false); ("error", `Assoc [ ("code", `String code); ("message", `String message) ]) ]

let action_list = [ "create"; "list"; "show"; "status"; "destroy"; "gc"; "init-spec"; "comms"; "dsh"; "bootstrap"; "provision"; "audit"; "mirror"; "bridge"; "quota"; "evidence"; "start"; "stop"; "snapshot"; "clone"; "reprovision"; "fleet"; "doctor"; "exec" ]
