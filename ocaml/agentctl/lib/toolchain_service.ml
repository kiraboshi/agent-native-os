(** P2 toolchain show/build CLI service. *)

let find_nix () =
  let path = Option.value ~default:"/usr/bin:/bin" (Sys.getenv_opt "PATH") in
  let p = String.split_on_char ':' path |> List.find_map (fun d -> let p = Filename.concat d "nix" in if Sys.file_exists p && not (Sys.is_directory p) then Some p else None) in
  match p with Some _ -> p | None -> Toolchain.find_nix ()

let show ~flake ~out_link = Toolchain.show ~flake ~out_link

let build ~flake ~out_link =
  let nix = find_nix () in
  match Toolchain.build_gate ~euid:(Unix.geteuid ()) ~flake ~flake_exists:(Sys.file_exists flake) ~nix_bin:nix with
  | Error e -> Error e
  | Ok () -> (
      match nix with
      | None -> Error "agentctl toolchain: nix not found"
      | Some bin ->
          let argv = Toolchain.build_argv ~nix_bin:bin ~flake ~out_link in
          let rc, out, err = Cell_provision_service.run_command (Array.of_list argv) in
          if rc <> 0 then Error (if err <> "" then err else out) else Ok (Toolchain.current_state ~out_link))
