(** Pure session-create configuration contracts. *)

let default_network ~host_policy =
  if host_policy = "isolated" || host_policy = "egress" then "isolated" else "host"

let resolve_network ~host_policy ~requested =
  match requested with
  | Some m when m <> "host" && m <> "isolated" -> Error "agentctl: --network must be host or isolated"
  | Some m -> Ok (if host_policy = "isolated" then "isolated" else m)
  | None -> Ok (if host_policy = "isolated" then "isolated" else default_network ~host_policy)

let parse_env items =
  let rec go acc = function
    | [] -> Ok (List.rev acc)
    | item :: rest ->
        (match String.index_opt item '=' with
         | Some i ->
             let k = String.sub item 0 i in
             let v = String.sub item (i + 1) (String.length item - i - 1) in
             go ((k, v) :: acc) rest
         | None -> Error (Printf.sprintf "agentctl: --env expects KEY=VALUE, got %S" item))
  in
  go [] items

let create_data ~id ~display ~cdp_port ~http_port ~network_mode ~fail_closed ~sandbox ~fs_grants ~device_grants ~service_account ~host_id ~environment =
  let fields =
    [
      ("id", `String id);
      ("display", `Int display);
      ("cdp_port", `Int cdp_port);
      ("http_port", `Int http_port);
      ("screen", `String "1280x800x24");
      ("pids", `Assoc []);
      ("status", `String "created");
      ("network_mode", `String network_mode);
      ("fail_closed", `Bool fail_closed);
      ("sandbox", `Bool sandbox);
      ("fs_grants", fs_grants);
      ("device_grants", device_grants);
    ]
  in
  fields
  @ (match service_account with Some a -> [ ("service_account", `String a) ] | None -> [])
  @ (match host_id with Some h -> [ ("host_id", `String h) ] | None -> [])
  @ (match environment with Some env -> [ ("environment", `Assoc (List.map (fun (k, v) -> (k, `String v)) env)) ] | None -> [])
  |> fun f -> `Assoc f

let exists_error ~id = Printf.sprintf "agentctl: session %s already exists (use --force or destroy)" id
let port_in_use_error ~kind ~port = Printf.sprintf "agentctl: %s port %d is in use" kind port
let display_socket_error ~display = Printf.sprintf "agentctl: display :%d already has a socket" display
let isolated_missing ~missing = "agentctl: --network isolated requires the host isolation tools: " ^ String.concat ", " missing
