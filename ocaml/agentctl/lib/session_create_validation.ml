(** Pure session-create validation and environment contracts. *)

let network_mode ~host_policy ~requested =
  match requested with
  | Some m when m <> "host" && m <> "isolated" -> Error "agentctl: --network must be host or isolated"
  | Some m -> Ok (if host_policy = "isolated" then "isolated" else m)
  | None -> Ok (if host_policy = "isolated" then "isolated" else if host_policy = "egress" then "isolated" else "host")

let missing_isolation_tools ~network_mode ~available =
  if network_mode = "isolated" then List.filter (fun b -> not (List.mem b available)) [ "unshare"; "nsenter"; "ip" ] else []

let parse_env items =
  let rec go acc = function
    | [] -> Ok (List.rev acc)
    | item :: rest ->
        (match String.index_opt item '=' with
         | Some i -> go ((String.sub item 0 i, String.sub item (i + 1) (String.length item - i - 1)) :: acc) rest
         | None -> Error (Printf.sprintf "agentctl: --env expects KEY=VALUE, got %S" item))
  in
  go [] items

let parse_fs_grants items =
  let parse item =
    match String.index_opt item ':' with
    | None -> Error (Printf.sprintf "agentctl: --fs-grant expects ro:/abs or rw:/abs, got %S" item)
    | Some i ->
        let mode = String.sub item 0 i in
        let path = String.sub item (i + 1) (String.length item - i - 1) in
        if (mode = "ro" || mode = "rw") && String.length path > 0 && path.[0] = '/' then Ok (mode, path)
        else Error (Printf.sprintf "agentctl: --fs-grant expects ro:/abs or rw:/abs, got %S" item)
  in
  let rec go acc = function [] -> Ok (List.rev acc) | x :: xs -> (match parse x with Ok g -> go (g :: acc) xs | Error e -> Error e) in
  go [] items

let parse_device_grants items = if List.for_all (fun p -> String.length p > 0 && p.[0] = '/') items then Ok items else Error "agentctl: --device-grant expects an absolute path"
let env_json env = `Assoc (List.map (fun (k, v) -> (k, `String v)) env)
let require_service_account = function Some _ -> true | None -> false
let port_free_required = true
let existing_session_error ~id = Printf.sprintf "agentctl: session %s already exists (use --force or destroy)" id
let port_in_use_error ~kind ~port = Printf.sprintf "agentctl: %s port %d is in use" kind port
let display_socket_error ~display = Printf.sprintf "agentctl: display :%d already has a socket" display
