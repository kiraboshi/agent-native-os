(** Toolchain inspection and state-only build preflight. *)

let current_state ~out_link =
  if Sys.file_exists out_link then
    let real = try Unix.realpath out_link with _ -> out_link in
    `Assoc [ ("out_link", `String out_link); ("store_path", `String real); ("bin", `String (Filename.concat out_link "bin")); ("exists", `Bool true) ]
  else `Assoc [ ("out_link", `String out_link); ("exists", `Bool false) ]

let show ~flake ~out_link =
  let flake_exists = Sys.file_exists flake in
  let lock = Filename.concat (Filename.dirname flake) "flake.lock" in
  let base = [ ("flake", `String flake); ("flake_exists", `Bool flake_exists); ("lock_exists", `Bool (Sys.file_exists lock)); ("lock", `String lock) ] in
  let cur = match current_state ~out_link with `Assoc f -> f | _ -> [] in
  `Assoc (base @ cur)

let build_gate ~euid ~flake ~flake_exists ~nix_bin =
  if euid <> 0 then Error "NEEDS_ROOT: building the flake toolchain needs the Nix daemon"
  else if not flake_exists then Error (Printf.sprintf "agentctl toolchain: flake not found: %s" flake)
  else if nix_bin = None then Error "agentctl toolchain: nix not found"
  else Ok ()

let build_argv ~nix_bin ~flake ~out_link =
  [ nix_bin; "--extra-experimental-features"; "nix-command flakes"; "build"; "path:" ^ Filename.dirname flake ^ "#agent-toolchain"; "--out-link"; out_link ]

let find_nix ?(env : string option) ?(which : string option) () =
  let cands = [ Option.value ~default:"" env; Option.value ~default:"" which; "/nix/var/nix/profiles/default/bin/nix"; "/run/current-system/sw/bin/nix" ] in
  List.find_opt (fun p -> p <> "" && Sys.file_exists p) cands
