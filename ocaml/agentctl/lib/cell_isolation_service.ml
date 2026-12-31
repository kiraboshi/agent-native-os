(** P2 cell isolation argv builder and effective isolation state. *)

let checkout_root () = Option.value ~default:(Sys.getcwd ()) (Sys.getenv_opt "AGENTCTL_CHECKOUT")

let policy_of_cell cell = match Json_util.member "network" cell with Some n -> Json_util.string_default "policy" n "loopback-only" | None -> "loopback-only"

let bwrap_available () =
  let path = Option.value ~default:"/usr/bin:/bin" (Sys.getenv_opt "PATH") in
  String.split_on_char ':' path |> List.exists (fun d -> Sys.file_exists (Filename.concat d "bwrap"))

let active ~cell = policy_of_cell cell <> "none" && bwrap_available ()

let egress_ready ~cell =
  match Json_util.member "network" cell with
  | Some n ->
      let egress = match Json_util.member "egress" n with Some (`List l) -> l <> [] | _ -> false in
      let state = Json_util.string_default "egress_state" n "" in
      let cid = match Json_util.member "id" cell with Some (`String id) -> id | _ -> "" in
      egress && state = "applied" && cid <> "" && Sys.file_exists (Exec.netns_path cid)
  | None -> false

let wrap ?seccomp_fd ?seccomp_path ~cell_id ~cell argv =
  if not (active ~cell) then argv
  else
    let cell_dir = match Json_util.member "root" cell with Some (`String r) -> r | _ -> "" in
    if cell_dir = "" then argv
    else
      let tier = Json_util.string_default "tier" cell "same-uid" in
      let uid = Json_util.int_default "uid" cell 0 in
      let gid = Json_util.int_default "gid" cell 0 in
      let runtime =
        match Sys.getenv_opt "HOME" with
        | Some h -> let p = Filename.concat h ".local/share/deepseek-harness/runtime" in if Sys.file_exists p && Sys.is_directory p then Some p else None
        | None -> None
      in
      let stage =
        match Json_util.member "root" cell with
        | Some (`String r) ->
            let state_root = Filename.dirname (Filename.dirname r) in
            let p = Filename.concat (Filename.concat (Filename.concat (Paths.runtime_of_root state_root) "cells") "msgboard") "" in
            let p = String.trim p in
            if Sys.file_exists p && Sys.is_directory p then Some p else None
        | _ -> None
      in
      Exec.wrap_cell_argv ~cell_id ~cell_dir ~checkout_root:(checkout_root ()) ~root:(Unix.geteuid () = 0) ~egress_ready:(egress_ready ~cell) ~tier ~uid ~gid ?dsh_runtime:runtime ?msgboard_stage:stage ?seccomp_fd ?seccomp_path argv

let cgroup_applied ~cell =
  match Json_util.member "cgroup" cell with
  | Some (`Assoc f) -> (match List.assoc_opt "applied" f with Some (`Assoc a) -> a <> [] | Some (`Bool b) -> b | _ -> false)
  | _ -> false

let seccomp_supported () = bwrap_available () && (try Seccomp_bpf.build_program () |> String.length > 0 with _ -> false)

let record ~cell =
  Policy.isolation_record ~tier:(Json_util.string_default "tier" cell "same-uid") ~active:(active ~cell) ~cgroup_applied:(cgroup_applied ~cell) ~seccomp_supported:(seccomp_supported ())
