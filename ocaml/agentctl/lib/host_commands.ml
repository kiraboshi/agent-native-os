(** State-only nested-host management commands. *)

let host_list ~root =
  let base = Filename.concat root "hosts" in
  let hosts =
    if Sys.file_exists base && Sys.is_directory base then
      Sys.readdir base |> Array.to_list |> List.sort String.compare |> List.filter_map (fun hid ->
          match State_store.read_host root hid with Ok j -> Some j | Error _ -> None)
    else []
  in
  `Assoc [ ("hosts", `List hosts) ]

let host_show ~root ~host_id =
  match State_store.read_host root host_id with
  | Ok j -> Ok j
  | Error e -> Error (Printf.sprintf "agentctl host: no such host: %s (%s)" host_id e)

let host_create ~root ~host_id ~force ~display_base ~port_base ~network_policy ~service_account ~stage_dir =
  if not (State_store.valid_host_id host_id) then Error "agentctl host: id must be short (<=24 chars, alnum/-/_) so the CUA socket path stays under SUN_LEN"
  else if List.mem network_policy [ "isolated"; "host"; "egress" ] = false then Error "agentctl host: --network-policy must be isolated, host or egress"
  else if service_account <> None then Error "NEEDS_ROOT: service-account hosts require root provisioning"
  else
    let hdir = State_store.host_dir root host_id in
    if Sys.file_exists hdir && not force then Error (Printf.sprintf "agentctl host: host %s already exists (use --force)" host_id)
    else
      let rec rm p = if Sys.file_exists p then if Sys.is_directory p then (Sys.readdir p |> Array.iter (fun n -> rm (Filename.concat p n)); Unix.rmdir p) else Unix.unlink p in
      if Sys.file_exists hdir then rm hdir;
      State_store.rec_mkdir (Filename.concat (Filename.concat hdir "runtime") "sessions");
      let record = State_store.host_record ~host_id ~root:hdir ~created_at:"1970-01-01T00:00:00Z" ~service_account:None ~display_base ~port_base ~network_policy ~stage_dir in
      State_store.write_host root host_id record;
      Ok record
