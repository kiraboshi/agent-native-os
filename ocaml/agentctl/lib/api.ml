(** Pure request validation and output-envelope behavior for the cell API. *)

type request = {
  action : string;
  cell_id : string option;
  text : string option;
  session : string option;
  mode : string;
  command : string list;
  confirm : string option;
  yes : bool;
  spec : string option;
  name : string option;
  apply : bool;
  check : bool;
  uninstall : bool;
  force : bool;
  interval : float;
  only : string option;
  online_timeout : float;
  skip_online_wait : bool;
}

let request_of_json (j : Yojson.Safe.t) : request =
  let params =
    match Json_util.member "params" j with
    | Some (`Assoc _ as p) -> p
    | _ -> `Assoc []
  in
  let scalar_string = function
    | `String s -> Some s
    | `Int i -> Some (string_of_int i)
    | `Float f -> Some (Printf.sprintf "%g" f)
    | `Bool b -> Some (string_of_bool b)
    | _ -> None
  in
  let cell_id =
    match Json_util.member "cell_id" params with
    | Some v when scalar_string v <> None -> scalar_string v
    | _ -> (
        match Json_util.member "id" params with
        | Some v -> scalar_string v
        | None -> None)
  in
  let command =
    match Json_util.member "command" params with
    | Some (`List xs) -> List.filter_map (function `String s -> Some s | _ -> None) xs
    | Some (`String s) -> List.init (String.length s) (fun i -> String.make 1 s.[i])
    | Some (`Assoc ((k, _) :: _)) -> [ k ]
    | _ -> []
  in
  let truthy k =
    match Json_util.member k params with
    | Some (`Bool b) -> b
    | Some (`Int i) -> i <> 0
    | Some (`Float f) -> f <> 0.0
    | Some (`String s) -> s <> ""
    | Some (`List (_ :: _)) -> true
    | Some (`Assoc (_ :: _)) -> true
    | _ -> false
  in
  {
    action = Json_util.string_default "action" j "";
    cell_id;
    text = Json_util.string_opt "text" params;
    session = Json_util.string_opt "session" params;
    mode = (match Json_util.string_opt "mode" params with Some m when m <> "" -> m | _ -> "queue");
    command;
    confirm = Json_util.string_opt "confirm" params;
    yes = truthy "yes";
    spec = Json_util.string_opt "spec" params;
    name = Json_util.string_opt "name" params;
    apply = truthy "apply";
    check = truthy "check";
    uninstall = truthy "uninstall";
    force = truthy "force";
    interval = (match Json_util.member "interval" params with Some (`Float x) -> x | Some (`Int x) -> float_of_int x | _ -> 2.0);
    only = Json_util.string_opt "only" params;
    online_timeout =
      (match Json_util.member "online_timeout" params with
      | Some (`Float x) when x <> 0.0 -> x
      | Some (`Int x) when x <> 0 -> float_of_int x
      | Some (`String s) -> (match float_of_string_opt (String.trim s) with Some x when x <> 0.0 -> x | _ -> 60.0)
      | _ -> 60.0);
    skip_online_wait = truthy "skip_online_wait";
  }

let validation_error (r : request) : (unit, Yojson.Safe.t) result =
  if not (List.mem r.action Cell_api_actions.all_names) then
    Error (Json_util.error "unknown_action" ("unknown cell action: " ^ r.action))
  else
  let needs_id =
    List.mem r.action [ "status"; "show"; "start"; "stop"; "destroy"; "bootstrap"; "provision"; "quota_show"; "dsh_session" ]
  in
  if needs_id && r.cell_id = None then
    Error (Json_util.error "cell_id_required" (Printf.sprintf "cell action '%s' needs cell_id" r.action))
  else if r.action = "prompt" && (match r.text with Some t -> String.trim t = "" | None -> true) then
    Error (Json_util.error "prompt_missing" "cell prompt needs text")
  else if r.action = "exec" && r.command = [] then
    Error (Json_util.error "exec_missing" "cell exec needs command")
  else if r.action = "provision" && not (r.apply || r.check || r.uninstall) then
    Ok ()
  else if r.action = "destroy" && not r.yes && r.confirm <> r.cell_id then
    Error (Json_util.error "confirm_required" (Printf.sprintf "destroy needs --confirm %s (or --json --yes)" (Option.value ~default:"" r.cell_id)))
  else Ok ()

let dispatch_action (r : request) : Cli_dispatch.action =
  match r.action with
  | "quota_show" -> Cli_dispatch.Quota
  | "dsh_session" -> Cli_dispatch.Dsh (Some "session")
  | "prompt" -> Cli_dispatch.Dsh (Some "prompt")
  | s -> Cli_dispatch.action_of_string s

let normalize_result ~rc ~(out : string) ~(err : string) : Yojson.Safe.t =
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
  let parsed =
    match rc, Json_util.has_ok parsed with
    | n, _ when n <> 0 ->
        (match Json_util.has_ok parsed with
        | Some false -> parsed
        | _ -> Json_util.error "cell_error" (if String.trim text <> "" then text else Printf.sprintf "rc=%d" n))
    | _, _ -> parsed
  in
  Json_util.with_ok (rc = 0) parsed

let response (id : Yojson.Safe.t option) (out : Yojson.Safe.t) : Yojson.Safe.t =
  `Assoc [ ("id", match id with Some v -> v | None -> `Null); ("out", out) ]

let line_of_response (id : Yojson.Safe.t option) (out : Yojson.Safe.t) : string =
  Yojson.Safe.to_string (response id out)
