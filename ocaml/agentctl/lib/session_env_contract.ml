(** Pure session environment and child-command contracts. *)

let minimal_env ~lang ~lc_all = [ ("PATH", "/usr/bin:/bin"); ("LANG", lang); ("LC_ALL", lc_all) ]
let strip_inherited = [ "WAYLAND_DISPLAY"; "DBUS_SESSION_BUS_ADDRESS"; "DESKTOP_SESSION" ]
let session_env ~service_account ~base_env ~display ~xauthority ~home ~dbus_socket ~tmp_dir ~atspi ~toolchain ~environment =
  let base =
    if service_account then minimal_env ~lang:(Option.value ~default:"C.UTF-8" (List.assoc_opt "LANG" base_env)) ~lc_all:(Option.value ~default:"C.UTF-8" (List.assoc_opt "LC_ALL" base_env))
    else List.filter (fun (k, _) -> not (List.mem k strip_inherited)) base_env
  in
  let env =
    [
      ("DISPLAY", display); ("XAUTHORITY", xauthority); ("HOME", home); ("XDG_CONFIG_HOME", Filename.concat home ".config");
      ("XDG_CACHE_HOME", Filename.concat home ".cache"); ("XDG_DATA_HOME", Filename.concat (Filename.concat home ".local") "share");
      ("XDG_STATE_HOME", Filename.concat (Filename.concat home ".local") "state"); ("XDG_RUNTIME_DIR", Filename.concat home ".runtime");
      ("DBUS_SESSION_BUS_ADDRESS", "unix:path=" ^ dbus_socket); ("TMPDIR", tmp_dir); ("CUA_DRIVER_TELEMETRY", "0");
      ("NO_AT_BRIDGE", if atspi then "0" else "1"); ("QT_ACCESSIBILITY", if atspi then "1" else "0");
    ]
  in
  let env = List.fold_left (fun e (k, v) -> (k, v) :: List.remove_assoc k e) base env in
  let env = match toolchain with
    | Some (bin, store_path, lock) -> (("PATH", bin ^ ":" ^ (Option.value ~default:"/usr/bin:/bin" (List.assoc_opt "PATH" env))) :: ("AGENTCTL_TOOLCHAIN", store_path) :: ("AGENTCTL_TOOLCHAIN_LOCK", lock) :: List.remove_assoc "PATH" (List.remove_assoc "AGENTCTL_TOOLCHAIN" (List.remove_assoc "AGENTCTL_TOOLCHAIN_LOCK" env)))
    | None -> env
  in
  List.fold_left (fun e (k, v) -> (k, v) :: List.remove_assoc k e) env environment

let child_prefix ~network_mode ~netns_pid ~service_creds ~sandbox =
  let net = if network_mode = "isolated" && netns_pid <> None then [ "nsenter"; Printf.sprintf "--net=/proc/%d/ns/net" (Option.get netns_pid) ] else [] in
  let setpriv = match service_creds with Some (uid, gid) -> [ "setpriv"; Printf.sprintf "--reuid=%d" uid; Printf.sprintf "--regid=%d" gid; "--clear-groups"; "--no-new-privs" ] | None -> [] in
  if sandbox then (net, setpriv) else (net @ setpriv, [])

let child_cmd ~network_mode ~netns_pid ~service_creds ~sandbox ~bwrap_args ~cmd =
  let net, setpriv = child_prefix ~network_mode ~netns_pid ~service_creds ~sandbox in
  if sandbox then net @ [ "bwrap" ] @ bwrap_args @ [ "--" ] @ setpriv @ cmd else net @ setpriv @ cmd

let tool_path ~toolchain ~stage_dir ~name ~fallback = match toolchain with Some bin -> let c = Filename.concat bin name in if Sys.file_exists c then c else (if stage_dir <> "" then Filename.concat stage_dir name else fallback) | None -> fallback
let child_python ~service_account ~toolchain ~stage_dir ~sys_executable = if service_account then (match toolchain with Some bin -> let c = Filename.concat bin "python3" in if Sys.file_exists c then c else Filename.concat stage_dir "python3" | None -> Filename.concat stage_dir "python3") else sys_executable
let netns_pid ~network_mode ~netns_pid ~alive = if network_mode = "isolated" && (match netns_pid with Some _ -> alive | None -> false) then netns_pid else None
