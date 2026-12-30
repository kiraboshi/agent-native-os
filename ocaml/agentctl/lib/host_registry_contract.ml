(** Pure host registry validation and listing contracts. *)

let host_state_names root =
  let base = Filename.concat root "hosts" in
  if not (Sys.file_exists base && Sys.is_directory base) then [] else
  Sys.readdir base |> Array.to_list |> List.sort String.compare |> List.filter_map (fun hid -> let p = Filename.concat (Filename.concat base hid) "state.json" in if Sys.file_exists p then Some p else None)

let list_response ~hosts = `Assoc [ ("hosts", `List hosts) ]
let show_missing ~host_id = Printf.sprintf "agentctl host: no such host: %s" host_id
let create_existing ~host_id = Printf.sprintf "agentctl host: host %s already exists (use --force)" host_id
let invalid_id_error = "agentctl host: id must be short (<=24 chars, alnum/-/_) so the CUA socket path stays under SUN_LEN"
let invalid_policy_error = "agentctl host: --network-policy must be isolated, host or egress"
let create_validation ~host_id ~network_policy ~service_account ~exists ~force =
  if not (State_store.valid_host_id host_id) then Error invalid_id_error
  else if not (List.mem network_policy [ "isolated"; "host"; "egress" ]) then Error invalid_policy_error
  else if service_account <> None then Error "NEEDS_ROOT: service-account hosts require root provisioning"
  else if exists && not force then Error (create_existing ~host_id)
  else Ok ()
let registry_read_error ~host_id = Printf.sprintf "agentctl host: no such host: %s" host_id
let host_state_path ~root ~host_id = State_store.host_state_path root host_id
let list_order = "sorted"
