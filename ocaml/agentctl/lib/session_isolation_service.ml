(** P2 session network/sandbox command wrapping (Python Session.child_cmd parity). *)

let find_binary name =
  let path = Option.value ~default:"/usr/bin:/bin" (Sys.getenv_opt "PATH") in
  String.split_on_char ':' path |> List.find_map (fun d -> let p = Filename.concat d name in if Sys.file_exists p && not (Sys.is_directory p) then Some p else None)

let bwrap_available () = find_binary "bwrap" <> None
let network_mode data = Json_util.string_default "network_mode" data "host"
let sandbox_requested data = Json_util.bool_default "sandbox" data false

let creds_of data =
  match Json_util.member "service_account" data with
  | Some (`String name) when name <> "" -> (match Session_credentials_service.lookup ~name with Ok (uid, gid) -> Some (uid, gid) | Error _ -> None)
  | _ -> None

let default_session_dir data =
  match Json_util.member "id" data with
  | Some (`String id) -> Filename.concat (Filename.concat (Filename.concat "/var/lib/agent-native-os" "runtime") "sessions") id
  | _ -> "/tmp"

let wrap ~session_dir ~data ~cmd =
  let mode = network_mode data in
  let sandbox = sandbox_requested data in
  let netns_pid = match Json_util.member "pids" data with Some (`Assoc xs) -> (match List.assoc_opt "netns" xs with Some (`Int p) -> Some p | _ -> None) | _ -> None in
  let prefix = match mode, netns_pid with "isolated", Some p when Sys.file_exists (Printf.sprintf "/proc/%d/ns/net" p) -> [ "nsenter"; Printf.sprintf "--net=/proc/%d/ns/net" p ] | _ -> [] in
  let creds = creds_of data in
  if sandbox then
    let fs = match Json_util.member "fs_grants" data with Some (`List xs) -> xs | _ -> [] in
    let dev = match Json_util.member "device_grants" data with Some (`List xs) -> List.filter_map (function `String p -> Some p | _ -> None) xs | _ -> [] in
    let sdir = session_dir in
    let unshare_user = creds = None in
    let inner = match creds with Some (uid, gid) -> [ "setpriv"; Printf.sprintf "--reuid=%d" uid; Printf.sprintf "--regid=%d" gid; "--clear-groups"; "--no-new-privs" ] | None -> [] in
    prefix @ Session_sandbox_service.wrap ~session_dir:sdir ~fs_grants:fs ~device_grants:dev ~unshare_user ~cmd:(inner @ cmd)
  else
    let prefix = match creds with Some (uid, gid) -> prefix @ [ "setpriv"; Printf.sprintf "--reuid=%d" uid; Printf.sprintf "--regid=%d" gid; "--clear-groups"; "--no-new-privs" ] | None -> prefix in
    prefix @ cmd

let check_sandbox ~data =
  if sandbox_requested data && not (bwrap_available ()) then Error "agentctl: sandbox requested but bubblewrap is missing"
  else Ok ()
