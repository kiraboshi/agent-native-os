(** Pure cell API envelope normalization contracts. *)

let action_needs_cell_id = function
  | "status" | "show" | "start" | "stop" | "destroy" | "bootstrap" | "provision" | "quota_show" | "dsh_session" -> true
  | _ -> false

let cell_id_required ~action = Json_util.error "cell_id_required" (Printf.sprintf "cell action '%s' needs cell_id" action)
let prompt_missing = Json_util.error "prompt_missing" "cell prompt needs text"
let exec_missing = Json_util.error "exec_missing" "cell exec needs command"
let unknown_action ~action = Json_util.error "unknown_action" ("unknown cell action: " ^ action)
let cell_error message = Json_util.error "cell_error" message

let validate_params ~action ~cell_id ~text ~command ~confirm ~yes =
  if action_needs_cell_id action && cell_id = None then Error (cell_id_required ~action)
  else if action = "prompt" && (match text with Some t -> String.trim t = "" | None -> true) then Error prompt_missing
  else if action = "exec" && command = [] then Error exec_missing
  else if action = "destroy" && not yes && confirm <> cell_id then
    Error (Json_util.error "confirm_required" (Printf.sprintf "destroy needs --confirm %s (or --json --yes)" (Option.value ~default:"" cell_id)))
  else Ok ()

let add_ok ~rc d =
  match Json_util.has_ok d with
  | Some _ -> d
  | None -> Json_util.with_ok (rc = 0) d

let normalize ~rc ~out ~err =
  let out = String.trim out in
  let err = String.trim err in
  let text = if out <> "" then out else err in
  let parsed =
    if String.trim text = "" then `Assoc [ ("ok", `Bool (rc = 0)) ]
    else match Yojson.Safe.from_string text with
      | (`Assoc _ as j) -> j
      | _ -> `Assoc [ ("ok", `Bool false); ("raw", `String text) ]
      | exception Yojson.Json_error _ -> `Assoc [ ("ok", `Bool false); ("raw", `String text) ]
  in
  let parsed = if rc <> 0 && Json_util.has_ok parsed <> Some false then cell_error (if String.trim text <> "" then text else Printf.sprintf "rc=%d" rc) else parsed in
  add_ok ~rc parsed

let response ~id ~out = Api.response id out
