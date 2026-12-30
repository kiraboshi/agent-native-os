(** Pure cell API action validation and dispatch tables. *)

type api_action =
  | List | Status | Show | Prompt | Dsh_session | Exec | Create | Start | Stop
  | Destroy | Provision | Bootstrap | Quota_show | Doctor

let action_of_string = function
  | "list" -> Some List | "status" -> Some Status | "show" -> Some Show
  | "prompt" -> Some Prompt | "dsh_session" -> Some Dsh_session
  | "exec" -> Some Exec | "create" -> Some Create | "start" -> Some Start
  | "stop" -> Some Stop | "destroy" -> Some Destroy | "provision" -> Some Provision
  | "bootstrap" -> Some Bootstrap | "quota_show" -> Some Quota_show
  | "doctor" -> Some Doctor | _ -> None

let action_name = function
  | List -> "list" | Status -> "status" | Show -> "show" | Prompt -> "prompt"
  | Dsh_session -> "dsh_session" | Exec -> "exec" | Create -> "create"
  | Start -> "start" | Stop -> "stop" | Destroy -> "destroy"
  | Provision -> "provision" | Bootstrap -> "bootstrap" | Quota_show -> "quota_show"
  | Doctor -> "doctor"

let requires_cell_id = function
  | Status | Show | Start | Stop | Destroy | Bootstrap | Provision | Quota_show | Dsh_session | Prompt | Exec -> true
  | _ -> false

let validate ~action ~cell_id ~text ~command ~confirm ~yes =
  match action_of_string action with
  | None -> Error (Json_util.error "unknown_action" ("unknown cell action: " ^ action))
  | Some a ->
      if requires_cell_id a && cell_id = None then Error (Json_util.error "cell_id_required" (Printf.sprintf "cell action %S needs cell_id" action))
      else if a = Prompt && (match text with Some t -> String.trim t = "" | None -> true) then Error (Json_util.error "prompt_missing" "cell prompt needs text")
      else if a = Exec && command = [] then Error (Json_util.error "exec_missing" "cell exec needs command")
      else if a = Destroy && not yes && confirm <> cell_id then Error (Json_util.error "confirm_required" (Printf.sprintf "destroy needs --confirm %s (or --json --yes)" (Option.value ~default:"" cell_id)))
      else Ok a

let provision_defaults ~apply ~check ~uninstall =
  if apply || check || uninstall then (apply, check, uninstall) else (false, true, false)

let quota_show_sub = "show"
let all_names = [ "list"; "status"; "show"; "prompt"; "dsh_session"; "exec"; "create"; "start"; "stop"; "destroy"; "provision"; "bootstrap"; "quota_show"; "doctor" ]
