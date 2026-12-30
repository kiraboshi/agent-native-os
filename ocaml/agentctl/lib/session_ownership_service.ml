(** P2 service-account session tree ownership setup. *)

let rec walk p f =
  if Sys.file_exists p then (
    f p;
    if Sys.is_directory p then Array.iter (fun n -> walk (Filename.concat p n) f) (Sys.readdir p))

let protected = Session_persistence.protected_session_files

let chown_tree ~root_dir ~uid ~gid =
  walk root_dir (fun p ->
      if p = root_dir then ()
      else
        let base = Filename.basename p in
        let is_link = (try (Unix.lstat p).st_kind = Unix.S_LNK with _ -> false) in
        if not (List.mem base protected) && not is_link then
          (try Unix.chown p uid gid with Unix.Unix_error _ -> ()))

let setup ~runtime ~sid =
  match State_store.read_session runtime sid with
  | Error e -> Error e
  | Ok (_, data) -> (
      match Json_util.member "service_account" data with
      | Some (`String name) when name <> "" -> (
          match Session_credentials_service.lookup ~name with
          | Error e -> Error e
          | Ok (uid, gid) ->
              let dir = State_store.session_dir runtime sid in
              (try Unix.chmod dir 0o755 with _ -> ());
              chown_tree ~root_dir:dir ~uid ~gid;
              Ok (`Assoc [ ("ok", `Bool true); ("session", `String sid); ("uid", `Int uid); ("gid", `Int gid) ]))
      | _ -> Ok (`Assoc [ ("ok", `Bool true); ("session", `String sid); ("service_account", `Null) ]))
