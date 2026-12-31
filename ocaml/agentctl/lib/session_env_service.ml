(** P2 full session child environment (Python Session.env parity). *)

let runtime_of_root = Paths.runtime_of_root

let env_list () = Array.to_list (Unix.environment ()) |> List.filter_map (fun s -> match String.index_opt s '=' with Some i -> Some (String.sub s 0 i, String.sub s (i + 1) (String.length s - i - 1)) | None -> None)

let toolchain_of data =
  match Json_util.member "toolchain" data with
  | Some (`Assoc f) ->
      (match List.assoc_opt "store_path" f with
       | Some (`String p) when Sys.file_exists (Filename.concat p "bin") ->
           let bin = match List.assoc_opt "bin" f with Some (`String b) -> b | _ -> Filename.concat p "bin" in
           let lock = match List.assoc_opt "lock" f with Some (`String l) -> l | _ -> "" in
           Some (bin, p, lock)
       | _ -> None)
  | _ -> None

let stage_dir () = Option.value ~default:"/var/lib/agentctl-service" (Sys.getenv_opt "AGENTCTL_STAGE_DIR")

let toolchain_fallback () =
  let cur = Filename.concat (stage_dir ()) "current" in
  if Sys.file_exists (Filename.concat cur "bin") then
    let lock = try let ic = open_in (Filename.concat (stage_dir ()) "current.lock") in let s = input_line ic in close_in ic; String.trim s with _ -> "" in
    Some (Filename.concat cur "bin", (try Unix.realpath cur with _ -> cur), lock)
  else None

let base_env ~runtime ~sid ~data =
  let home = Session_paths.home (State_store.session_dir runtime sid) in
  let display = Printf.sprintf ":%d" (Json_util.int_default "display" data 98) in
  let xauth = Session_paths.xauthority (State_store.session_dir runtime sid) in
  let dbus_sock = Printf.sprintf "/tmp/agentctl-%s-dbus.sock" sid in
  let tmp = Session_paths.tmp_dir sid in
  let atspi = Json_util.bool_default "atspi" data false in
  let service_account = match Json_util.member "service_account" data with Some (`String s) when s <> "" -> Some s | _ -> None in
  let base =
    if service_account <> None then
      let lang = match Sys.getenv_opt "LANG" with Some l when l <> "" -> l | _ -> "C.UTF-8" in
      let lc = match Sys.getenv_opt "LC_ALL" with Some l when l <> "" -> l | _ -> "C.UTF-8" in
      [ ("PATH", "/usr/bin:/bin"); ("LANG", lang); ("LC_ALL", lc) ]
    else List.filter (fun (k, _) -> not (List.mem k [ "WAYLAND_DISPLAY"; "DBUS_SESSION_BUS_ADDRESS"; "DESKTOP_SESSION" ])) (env_list ())
  in
  let env =
    [
      ("DISPLAY", display); ("XAUTHORITY", xauth); ("HOME", home); ("XDG_CONFIG_HOME", Filename.concat home ".config");
      ("XDG_CACHE_HOME", Filename.concat home ".cache"); ("XDG_DATA_HOME", Filename.concat (Filename.concat home ".local") "share");
      ("XDG_STATE_HOME", Filename.concat (Filename.concat home ".local") "state"); ("XDG_RUNTIME_DIR", Filename.concat home ".runtime");
      ("DBUS_SESSION_BUS_ADDRESS", "unix:path=" ^ dbus_sock); ("TMPDIR", tmp); ("CUA_DRIVER_TELEMETRY", "0");
      ("NO_AT_BRIDGE", if atspi then "0" else "1"); ("QT_ACCESSIBILITY", if atspi then "1" else "0");
    ]
  in
  let env = List.fold_left (fun e (k, v) -> (k, v) :: List.remove_assoc k e) base env in
  let tc = match toolchain_of data with Some t -> Some t | None -> toolchain_fallback () in
  let env =
    match tc with
    | Some (bin, store_path, lock) ->
        let path = Option.value ~default:"/usr/bin:/bin" (List.assoc_opt "PATH" env) in
        ("PATH", bin ^ ":" ^ path) :: ("AGENTCTL_TOOLCHAIN", store_path) :: ("AGENTCTL_TOOLCHAIN_LOCK", lock)
        :: List.remove_assoc "PATH" (List.remove_assoc "AGENTCTL_TOOLCHAIN" (List.remove_assoc "AGENTCTL_TOOLCHAIN_LOCK" env))
    | None -> env
  in
  match Json_util.member "environment" data with
  | Some (`Assoc kv) -> List.fold_left (fun e (k, v) -> (k, (match v with `String s -> s | _ -> Yojson.Safe.to_string v)) :: List.remove_assoc k e) env kv
  | _ -> env
