(** Path resolution shared by the agentctl controller. *)

let env_path name =
  match Sys.getenv_opt name with
  | Some v when String.trim v <> "" -> Some v
  | _ -> None

let expand_home p =
  if String.length p > 0 && p.[0] = '~' then
    match Sys.getenv_opt "HOME" with
    | Some h -> h ^ String.sub p 1 (String.length p - 1)
    | None -> p
  else p

let resolve_host_root ?root_arg ?(checkout_root : string = "") () =
  match root_arg with
  | Some p when p <> "" -> Filename.concat (Sys.getcwd ()) p |> fun _ -> p
  | _ -> (match env_path "AGENTCTL_ROOT" with Some p -> expand_home p | None -> checkout_root)

let resolve_runtime_dir ?(root : string = "") ?runtime_arg () =
  match runtime_arg with
  | Some p when p <> "" -> expand_home p
  | _ -> (match env_path "AGENTCTL_RUNTIME" with Some p -> expand_home p | None -> Filename.concat root "runtime")

let host_root ?root_arg ?host_id ?(checkout_root : string = "") () =
  let base = resolve_host_root ?root_arg ~checkout_root () in
  match host_id with Some h when h <> "" -> Filename.concat (Filename.concat base "hosts") h | _ -> base

let host_runtime ?root_arg ?host_id ?runtime_arg ?(checkout_root : string = "") () =
  let r = host_root ?root_arg ?host_id ~checkout_root () in
  resolve_runtime_dir ~root:r ?runtime_arg ()

let assert_sun_len path =
  let n = String.length path in
  if n >= 108 then
    Error (Printf.sprintf "agentctl: socket path is %d bytes, over the SUN_LEN limit of 107: %s" n path)
  else Ok ()

(** Runtime dir for a state root, honoring AGENTCTL_RUNTIME like Python. *)
let runtime_of_root root =
  match env_path "AGENTCTL_RUNTIME" with
  | Some p -> expand_home p
  | None -> Filename.concat root "runtime"
