(** P2 full session creation parity: validation, force replacement, and state. *)

let runtime root = Filename.concat root "runtime"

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

let create ~root ~display ~cdp_port ~http_port ~network_mode ~fail_closed ~sandbox ~fs_grants ~device_grants ~service_account ~force ~environment =
  let rt = runtime root in
  let sid = Session_store.session_id_of_display display in
  let sdir = State_store.session_dir rt sid in
  if Sys.file_exists (State_store.session_state_path rt sid) && not force then Error (Session_create_validation.existing_session_error ~id:sid)
  else
    let missing = Session_create_validation.missing_isolation_tools ~network_mode ~available:[ "unshare"; "nsenter"; "ip" ] in
    if missing <> [] then Error (Session_create.isolated_missing ~missing)
    else
      match parse_fs_grants fs_grants, parse_env environment with
      | Error e, _ | _, Error e -> Error e
      | Ok fs, Ok env ->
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
                let data = match data with
                  | `Assoc f ->
                      let fields = [ ("fail_closed", `Bool fail_closed); ("sandbox", `Bool sandbox); ("fs_grants", `List fs); ("device_grants", `List (List.map (fun p -> `String p) device_grants)) ]
                        @ (match service_account with Some a -> [ ("service_account", `String a) ] | None -> [])
                        @ (match env with [] -> [] | xs -> [ ("environment", `Assoc (List.map (fun (k, v) -> (k, `String v)) xs)) ]) in
                      `Assoc (fields @ f)
                  | _ -> data
                in
                State_store.write_session rt sid data;
                (match service_account with
                | Some _ -> (match Session_ownership_service.setup ~runtime:rt ~sid with Ok _ -> () | Error _ -> ())
                | None -> ());
                Ok data)
