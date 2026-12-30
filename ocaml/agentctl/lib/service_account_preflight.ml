(** P2 service-account preflight checks and root-gate responses. *)

let required_stage_bins = [ "python3"; "cua-driver"; "chrome"; "ffmpeg"; "import"; "Xvfb"; "xfwm4"; "mcookie"; "xauth"; "xprop" ]

let check ~name ~stage_dir =
  match Session_credentials_service.lookup ~name with
  | Error _ -> Error (true, Service_account.needs_root_message ~name)
  | Ok (uid, gid) ->
      if uid < 100 || gid = 0 then Error (false, Printf.sprintf "agentctl: refusing legacy/privileged account %S (uid=%d gid=%d); use a dedicated system service account" name uid gid)
      else
        let manifest = Filename.concat stage_dir "manifest.sha256" in
        if not (Sys.file_exists manifest) then Error (true, Service_account.needs_root_message ~name)
        else
          let bin = Filename.concat stage_dir "bin" in
          let missing = List.filter (fun b -> let p = Filename.concat bin b in not (Sys.file_exists p && (try Unix.access p [ Unix.X_OK ]; true with _ -> false))) required_stage_bins in
          if missing <> [] then Error (true, "NEEDS_ROOT: missing service staging executables: " ^ String.concat ", " missing)
          else Ok (uid, gid)
