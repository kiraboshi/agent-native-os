(** Pure host configuration path and lock contracts. *)

let host_lock_suffix = ".host.lock"
let host_lock_name host_id = "." ^ host_id ^ host_lock_suffix
let host_root ~base ~host_id = match host_id with Some h when h <> "" -> Filename.concat (Filename.concat base "hosts") h | _ -> base
let runtime_dir ~root ~runtime_arg ~env_runtime = match runtime_arg with Some r when String.trim r <> "" -> r | _ -> (match env_runtime with Some r when String.trim r <> "" -> r | _ -> Filename.concat root "runtime")
let sessions_dir runtime = Filename.concat runtime "sessions"
let evidence_dir root = Filename.concat root "evidence"
let hosts_dir ~base = Filename.concat base "hosts"
let tools_dir ~root ~checkout = let d = Filename.concat root "tools" in if Sys.file_exists d && Sys.is_directory d then d else Filename.concat checkout "tools"
let www_dir ~root ~checkout = let d = Filename.concat root "www" in if Sys.file_exists d && Sys.is_directory d then d else Filename.concat checkout "www"
let host_id ~cli ~env = match cli with Some h when h <> "" -> h | _ -> (match env with Some h -> h | None -> "")
let host_config_record ~host_id ~root ~runtime ~sessions ~stage_dir = `Assoc [ ("host_id", `String host_id); ("root", `String root); ("runtime", `String runtime); ("sessions", `String sessions); ("stage_dir", `String stage_dir) ]
let stage_dir ~cli ~env ~default = match cli with Some s when String.trim s <> "" -> s | _ -> (match env with Some s when String.trim s <> "" -> s | _ -> default)
