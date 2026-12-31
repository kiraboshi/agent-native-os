(** Pure command-plan builders for host execution boundaries.

No process is spawned here. These builders keep argv construction, privilege
drops, and path checks testable without touching a live session or cell.
*)

let mask_dirs = [ "/home"; "/root" ]

let setpriv_args uid gid =
  [ "setpriv"; Printf.sprintf "--reuid=%d" uid; Printf.sprintf "--regid=%d" gid;
    "--clear-groups"; "--no-new-privs"; "--inh-caps=-all";
    "--ambient-caps=-all"; "--bounding-set=-all"; "--" ]

let netns_path cell_id = Filename.concat "/run/netns" ("cell-" ^ cell_id)

let netns_enter_argv ~root cell_id argv =
  let nsenter = "/usr/bin/nsenter" in
  let enter = nsenter :: ("--net=" ^ netns_path cell_id) :: "--" :: argv in
  if root then enter else "sudo" :: "-n" :: enter

let ancestor_dirs path =
  let parts = String.split_on_char '/' path |> List.filter (fun p -> p <> "") in
  let rec loop acc cur = function
    | [] -> List.rev acc
    | [ _last ] -> List.rev acc
    | part :: rest ->
        let cur = cur ^ "/" ^ part in
        loop (cur :: acc) cur rest
  in
  loop [] "" parts

let add_dir_chain args path =
  List.fold_left (fun acc dir -> acc @ [ "--perms"; "0755"; "--dir"; dir ]) args (ancestor_dirs path)

let bwrap_args ~cell_dir ~checkout_root ?dsh_runtime ?msgboard_stage ?(root = false) ?(egress_ready = false) () =
  let args = [ "--unshare-pid"; "--unshare-ipc"; "--unshare-uts" ] in
  let args = if egress_ready then args else args @ [ "--unshare-net" ] in
  let args = args @ [ "--new-session" ] in
  let args = if (not root) && not egress_ready then "--unshare-user" :: args else args in
  let args = args @ [ "--ro-bind"; "/"; "/" ] in
  let args = if Sys.file_exists "/nix" then args @ [ "--ro-bind"; "/nix"; "/nix" ] else args in
  let args = List.fold_left (fun a d -> a @ [ "--tmpfs"; d ]) args mask_dirs in
  let args = args @ [ "--tmpfs"; "/tmp"; "--proc"; "/proc"; "--dev"; "/dev" ] in
  let args = add_dir_chain args checkout_root in
  let args = args @ [ "--ro-bind"; checkout_root; checkout_root ] in
  let args = match dsh_runtime with Some rt -> let a = add_dir_chain args rt in a @ [ "--ro-bind"; rt; rt ] | None -> args in
  let args = match msgboard_stage with Some st -> let a = add_dir_chain args st in a @ [ "--ro-bind"; st; st ] | None -> args in
  let args = add_dir_chain args cell_dir in
  args @ [ "--bind"; cell_dir; cell_dir ]

let wrap_cell_argv ~cell_id ~cell_dir ~checkout_root ?dsh_runtime ?msgboard_stage ?(root = false) ?(egress_ready = false) ?seccomp_fd ?seccomp_path ?(tier = "same-uid") ?(uid = 0) ?(gid = 0) argv =
  if tier = "same-uid" && not egress_ready then
    (* The Python implementation only activates isolation when bwrap is
       available; callers pass egress_ready=false for the normal tier-1 path. *)
    [ "bwrap"; "--unshare-pid"; "--unshare-ipc"; "--unshare-uts"; "--unshare-net";
      "--new-session"; "--unshare-user"; "--ro-bind"; "/"; "/" ]
    @ (if Sys.file_exists "/nix" then [ "--ro-bind"; "/nix"; "/nix" ] else [])
    @ List.concat_map (fun d -> [ "--tmpfs"; d ]) mask_dirs
    @ [ "--tmpfs"; "/tmp"; "--proc"; "/proc"; "--dev"; "/dev" ]
    @ add_dir_chain [] checkout_root
    @ [ "--ro-bind"; checkout_root; checkout_root ]
    @ (match dsh_runtime with Some rt -> add_dir_chain [] rt @ [ "--ro-bind"; rt; rt ] | None -> [])
    @ (match msgboard_stage with Some st -> add_dir_chain [] st @ [ "--ro-bind"; st; st ] | None -> [])
    @ add_dir_chain [] cell_dir @ [ "--bind"; cell_dir; cell_dir; "--" ] @ argv
  else
    let inner =
      if tier = "service-account" then
        [ "/bin/sh"; "-c"; "mount -o remount,hidepid=2 /proc 2>/dev/null || true; exec \"$@\""; "cell-pre" ]
        @ setpriv_args uid gid @ argv
      else argv
    in
    let via_sudo = (not root) && egress_ready in
    let args = bwrap_args ~cell_dir ~checkout_root ?dsh_runtime ?msgboard_stage ~root ~egress_ready () in
    let args =
      match seccomp_fd with
      | None -> args
      | Some fd -> if via_sudo then (match seccomp_path with Some _ -> args @ [ "--seccomp"; "3" ] | None -> args) else args @ [ "--seccomp"; string_of_int fd ]
    in
    let wrapped = "bwrap" :: args @ [ "--" ] @ inner in
    if via_sudo && seccomp_path <> None && seccomp_fd <> None then
      let p = Option.get seccomp_path in
      let q = if String.contains p ' ' || String.contains p '\'' then "'" ^ String.concat "'\\''" (String.split_on_char '\'' p) ^ "'" else p in
      [ "sudo"; "-n"; "/usr/bin/nsenter"; "--net=" ^ netns_path cell_id; "--"; "/bin/sh"; "-c"; Printf.sprintf "exec \"$@\" 3<%s" q; "cell-seccomp" ] @ wrapped
    else if egress_ready then netns_enter_argv ~root cell_id wrapped
    else wrapped

let pid_alive pid =
  if pid <= 0 then false
  else try Unix.kill pid 0; true with Unix.Unix_error _ -> false

let port_open ~host ~port = Net_probe.tcp_open ~host ~port ~timeout:0.5
