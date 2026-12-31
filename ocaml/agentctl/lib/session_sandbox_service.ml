(** P2 session sandbox bwrap argument construction. *)

let ro_roots = [ "/usr"; "/bin"; "/sbin"; "/lib"; "/lib64"; "/etc"; "/nix"; "/opt/agent-native-os"; "/var/lib/agentctl-service"; "/sys" ]
let base_dirs = [ "/usr"; "/bin"; "/sbin"; "/lib"; "/lib64"; "/etc"; "/nix"; "/opt"; "/var"; "/var/lib"; "/sys" ]
let parent_dirs path =
  let parts = String.split_on_char '/' path |> List.filter (fun p -> p <> "") in
  let rec go acc cur = function
    | [] | [ _ ] -> List.rev acc
    | p :: rest -> let cur = cur ^ "/" ^ p in go (cur :: acc) cur rest
  in
  go [] "" parts

let add_dirs args dirs = List.fold_left (fun a d -> a @ [ "--dir"; d ]) args dirs

let args ~session_dir ~fs_grants ~device_grants ~unshare_user =
  let args = [ "--unshare-ipc"; "--unshare-uts"; "--unshare-cgroup-try" ] in
  let args = if unshare_user then "--unshare-user" :: args else args in
  let args = add_dirs args base_dirs in
  let args = List.fold_left (fun a p -> if Sys.file_exists p then a @ [ "--ro-bind"; p; p ] else a) args ro_roots in
  let args = args @ [ "--proc"; "/proc"; "--dev"; "/dev"; "--tmpfs"; "/dev/shm" ] in
  let args = add_dirs args [ "/var"; "/var/lib"; "/var/lib/agent-native-os"; "/var/lib/agent-native-os/runtime"; "/var/lib/agent-native-os/runtime/sessions"; "/tmp" ] in
  let args = args @ [ "--bind"; session_dir; session_dir; "--bind"; "/tmp"; "/tmp" ] in
  let evidence =
    let rec up p n = if n = 0 then p else up (Filename.dirname p) (n - 1) in
    (* session_dir = <root>/runtime/sessions/<sid> *)
    let root = up session_dir 3 in
    Filename.concat root "evidence"
  in
  let args = if Sys.file_exists evidence then add_dirs args (parent_dirs evidence) @ [ "--bind"; evidence; evidence ] else args in
  let args = List.fold_left (fun a g ->
      let path = match Json_util.member "path" g with Some (`String p) -> p | _ -> "" in
      let mode = match Json_util.member "mode" g with Some (`String m) -> m | _ -> "ro" in
      if String.length path > 0 && path.[0] = '/' then
        let a = add_dirs a (parent_dirs path) in
        a @ [ (if mode = "ro" then "--ro-bind" else "--bind"); path; path ]
      else a) args fs_grants
  in
  List.fold_left (fun a p ->
      if String.length p > 0 && p.[0] = '/' then
        let a = add_dirs a (parent_dirs p) in a @ [ "--dev-bind"; p; p ]
      else a) args device_grants

let wrap ~session_dir ~fs_grants ~device_grants ~unshare_user ~cmd =
  [ "bwrap" ] @ args ~session_dir ~fs_grants ~device_grants ~unshare_user @ [ "--" ] @ cmd
