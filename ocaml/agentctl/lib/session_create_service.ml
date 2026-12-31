(** P2 full session creation parity: validation, force replacement, and state. *)

let runtime root = Paths.runtime_of_root root

let parse_fs_grants items =
  let parse item =
    match String.index_opt item ':' with
    | None -> Error (Printf.sprintf "agentctl: --fs-grant expects ro:/abs or rw:/abs, got %S" item)
    | Some i ->
        let mode = String.sub item 0 i in
        let path = String.sub item (i + 1) (String.length item - i - 1) in
        if (mode = "ro" || mode = "rw") && String.length path > 0 && path.[0] = '/' then Ok (`Assoc [ ("mode", `String mode); ("path", `String path) ])
        else Error (Printf.sprintf "agentctl: --fs-grant expects ro:/abs or rw:/abs, got %S" item)
  in
  let rec go acc = function [] -> Ok (List.rev acc) | x :: xs -> (match parse x with Ok g -> go (g :: acc) xs | Error e -> Error e) in
  go [] items

let parse_env items =
  let rec go acc = function
    | [] -> Ok (List.rev acc)
    | item :: rest -> (match String.index_opt item '=' with Some i -> go ((String.sub item 0 i, String.sub item (i + 1) (String.length item - i - 1)) :: acc) rest | None -> Error (Printf.sprintf "agentctl: --env expects KEY=VALUE, got %S" item))
  in
  go [] items

let host_policy_of_root root =
  match State_store.read_json (Filename.concat root "state.json") with
  | Ok j -> Policy.host_network_policy ~state:j ()
  | Error _ -> "isolated"

let toolchain_record () =
  let stage = match Sys.getenv_opt "AGENTCTL_STAGE_DIR" with Some v when String.trim v <> "" -> String.trim v | _ -> "/var/lib/agentctl-service" in
  let cur = Filename.concat stage "current" in
  if not (Sys.file_exists (Filename.concat cur "bin") && Sys.is_directory (Filename.concat cur "bin")) then None
  else
    let lock =
      match State_store.read_file (Filename.concat stage "current.lock") with Some s -> String.trim s | None -> ""
    in
    let real =
      try Unix.realpath cur with _ -> cur
    in
    Some (`Assoc [ ("store_path", `String real); ("bin", `String (Filename.concat cur "bin")); ("out_link", `String cur); ("lock", `String lock) ])

let port_in_use port =
  Net_probe.tcp_open ~host:"127.0.0.1" ~port ~timeout:0.2

let normalize_fs_grants fs =
  List.map (fun g -> match g with `Assoc f -> `Assoc (List.map (fun (k, v) -> if k = "path" then (k, `String (try Unix.realpath (Json_util.string_default "path" g "") with _ -> Json_util.string_default "path" g "")) else (k, v)) f) | _ -> g) fs

let create ?(host_id = None) ?(sandbox_config = None) ~root ~display ~cdp_port ~http_port ~network_mode ~fail_closed ~sandbox ~fs_grants ~device_grants ~service_account ~force ~environment () =
  let host_id = match host_id with Some _ -> host_id | None -> (match Sys.getenv_opt "AGENTCTL_HOST" with Some h when String.trim h <> "" -> Some (String.trim h) | _ -> None) in
  let host_policy = host_policy_of_root root in
  let resolved_network =
    match Session_create_validation.network_mode ~host_policy ~requested:(Some network_mode) with
    | Ok m -> m
    | Error e -> ignore e; network_mode
  in
  let network_mode = if host_policy = "isolated" then "isolated" else resolved_network in
  let rt = runtime root in
  let sid = Session_store.session_id_of_display display in
  let sdir = State_store.session_dir rt sid in
  if port_in_use cdp_port then Error (Session_create.port_in_use_error ~kind:"cdp" ~port:cdp_port)
  else if port_in_use http_port then Error (Session_create.port_in_use_error ~kind:"http" ~port:http_port)
  else if Sys.file_exists (Printf.sprintf "/tmp/.X11-unix/X%d" display) then Error (Session_create.display_socket_error ~display)
  else if List.exists (fun p -> String.length p = 0 || p.[0] <> '/') device_grants then Error "agentctl: --device-grant expects an absolute path"
  else
  if Sys.file_exists (State_store.session_state_path rt sid) && not force then Error (Session_create_validation.existing_session_error ~id:sid)
  else
    let missing = Session_create_validation.missing_isolation_tools ~network_mode ~available:[ "unshare"; "nsenter"; "ip" ] in
    if missing <> [] then Error (Session_create.isolated_missing ~missing)
    else
      match parse_fs_grants fs_grants, parse_env environment with
      | Error e, _ | _, Error e -> Error e
      | Ok fs, Ok env ->
          let policy_result = Sandbox_policy_service.load ~host_policy ~resolved_network:network_mode ~fs_grants:(List.map (fun g -> (Json_util.string_default "mode" g "rw", Json_util.string_default "path" g "")) fs) ~sandbox_config in
          (match policy_result with Error e -> Error e | Ok _ ->
          if sandbox && not (Session_isolation_service.bwrap_available ()) then Error "agentctl: --sandbox requires the toolchain bubblewrap binary"
          else
            let preflight_ok = match service_account with
              | Some name -> (match Service_account_preflight.check ~name ~stage_dir:"/var/lib/agentctl-service" with Error (_, e) -> Error e | Ok _ -> Ok ())
              | None -> Ok ()
            in
            (match preflight_ok with
            | Error e -> Error e
            | Ok () ->
            if force && Sys.file_exists sdir then (
              (try Session_destroy_service.run ~root ~sid |> ignore with _ -> ()));
            match Session_store.create ~runtime:rt ~display ~cdp_port ~http_port ~network_mode with
            | Error e -> Error e
            | Ok data ->
                let policy = Sandbox_policy_service.load ~host_policy ~resolved_network:network_mode ~fs_grants:(List.map (fun g -> (Json_util.string_default "mode" g "rw", Json_util.string_default "path" g "")) fs) ~sandbox_config in
                let policy = match policy with Ok p -> Some p | Error _ -> None in
                let fs =
                  match policy with Some p -> Sandbox_policy_service.fold_mounts ~fs_grants:fs p | None -> fs
                in
                let data = match data with
                  | `Assoc f ->
                      let fs = normalize_fs_grants fs in
                      let fields =
                        [ ("fail_closed", `Bool fail_closed); ("sandbox", `Bool sandbox); ("fs_grants", `List fs); ("device_grants", `List (List.map (fun p -> `String p) device_grants)) ]
                        @ (match policy with Some p -> [ ("sandbox_policy", p) ] | None -> [])
                        @ (match service_account with Some a -> [ ("service_account", `String a) ] | None -> [])
                        @ (match host_id with Some h -> [ ("host_id", `String h) ] | None -> [])
                        @ (match toolchain_record () with Some tc -> [ ("toolchain", tc) ] | None -> [])
                        @ (match env with [] -> [] | xs -> [ ("environment", `Assoc (List.map (fun (k, v) -> (k, `String v)) xs)) ])
                      in
                      let override = List.map fst fields in
                      `Assoc (fields @ List.filter (fun (k, _) -> not (List.mem k override)) f)
                  | _ -> data
                in
                State_store.write_session rt sid data;
                (match service_account with
                | Some _ -> (match Session_ownership_service.setup ~runtime:rt ~sid with Ok _ -> () | Error _ -> ())
                | None -> ());
                Ok data))
