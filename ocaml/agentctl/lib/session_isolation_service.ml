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
  if mode = "isolated" && not sandbox then [ "bwrap"; "--unshare-net"; "--new-session"; "--ro-bind"; "/"; "/"; "--tmpfs"; "/home"; "--tmpfs"; "/root"; "--tmpfs"; "/tmp"; "--proc"; "/proc"; "--dev"; "/dev"; "--" ] @ cmd
  else cmd

let check_sandbox ~data =
  if sandbox_requested data && not (bwrap_available ()) then Error "agentctl: sandbox requested but bubblewrap is missing"
  else Ok ()
