(** P2 session network/sandbox command wrapping. *)

let find_binary name =
  let path = Option.value ~default:"/usr/bin:/bin" (Sys.getenv_opt "PATH") in
  String.split_on_char ':' path |> List.find_map (fun d -> let p = Filename.concat d name in if Sys.file_exists p && not (Sys.is_directory p) then Some p else None)

let bwrap_available () = find_binary "bwrap" <> None
let network_mode data = Json_util.string_default "network_mode" data "host"
let sandbox_requested data = Json_util.bool_default "sandbox" data false

let wrap ~data ~cmd =
  let mode = network_mode data in
  let sandbox = sandbox_requested data in
  if sandbox then
    let fs = match Json_util.member "fs_grants" data with Some (`List xs) -> xs | _ -> [] in
    let dev = match Json_util.member "device_grants" data with Some (`List xs) -> List.filter_map (function `String p -> Some p | _ -> None) xs | _ -> [] in
    let session_dir = match Json_util.member "id" data with Some (`String id) -> "/tmp/agentctl-session-" ^ id | _ -> "/tmp" in
    Session_sandbox_service.wrap ~session_dir ~fs_grants:fs ~device_grants:dev ~unshare_user:true ~cmd
  else if mode = "isolated" then [ "bwrap"; "--unshare-net"; "--new-session"; "--ro-bind"; "/"; "/"; "--tmpfs"; "/home"; "--tmpfs"; "/root"; "--tmpfs"; "/tmp"; "--proc"; "/proc"; "--dev"; "/dev"; "--" ] @ cmd
  else cmd

let check_sandbox ~data =
  if sandbox_requested data && not (bwrap_available ()) then Error "agentctl: sandbox requested but bubblewrap is missing"
  else Ok ()
