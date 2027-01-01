(** State-only session creation and lifecycle persistence. *)

let now_iso () = Json_util.now_iso ()

let session_id_of_display display = Printf.sprintf "session-%d" display

let validate_display display =
  if display < 1 || display > 65535 then Error "agentctl: invalid display" else Ok ()

let default_state ~display ~cdp_port ~http_port ~network_mode =
  `Assoc
    [
      ("id", `String (session_id_of_display display));
      ("created_at", `String (now_iso ()));
      ("display", `Int display);
      ("cdp_port", `Int cdp_port);
      ("http_port", `Int http_port);
      ("screen", `String "1280x800x24");
      ("pids", `Assoc []);
      ("status", `String "created");
      ("network_mode", `String network_mode);
      ("fail_closed", `Bool false);
      ("sandbox", `Bool false);
      ("fs_grants", `List []);
      ("device_grants", `List []);
    ]

let create ~runtime ~display ~cdp_port ~http_port ~network_mode =
  match validate_display display with
  | Error e -> Error e
  | Ok () ->
      let sid = session_id_of_display display in
      let sdir = State_store.session_dir runtime sid in
      if Sys.file_exists (State_store.session_state_path runtime sid) then
        Error (Printf.sprintf "agentctl: session %s already exists (use --force or destroy)" sid)
      else
        let dirs = [ "home"; "logs"; "home/.config"; "home/.cache"; "home/.local/share"; "home/.local/state"; "home/.state"; "home/.runtime"; "home/tmp"; "home/Downloads" ] in
        List.iter (fun p -> State_store.rec_mkdir (Filename.concat sdir p)) dirs;
        Unix.chmod (Filename.concat sdir "home/tmp") 0o700;
        Unix.chmod (Filename.concat sdir "home/.runtime") 0o700;
        let data = default_state ~display ~cdp_port ~http_port ~network_mode in
        State_store.write_session runtime sid data;
        let audit = State_store.session_audit_path runtime sid in
        let rec_ =
          `Assoc
            [
              ("ts", `String (Json_util.now_iso ()));
              ("event", `String "session_created");
              ("action", `String "session_created");
              ("actor", `String "controller");
              ("session", `String sid);
              ("id", `String sid);
              ("display", `String (Printf.sprintf ":%d" display));
              ("cdp_port", `Int cdp_port);
              ("http_port", `Int http_port);
              ("service_account", `Null);
            ]
        in
        ignore (Audit_store.append ~genesis:Audit.genesis_hash audit rec_);
        (try ignore (Audit_store.append ~genesis:Audit.genesis_hash (Host_audit.audit_path runtime) rec_) with _ -> ());
        Ok data

let destroy ~runtime ~sid =
  match State_store.read_session runtime sid with
  | Error e -> Error e
  | Ok _ ->
      let dir = State_store.session_dir runtime sid in
      let rec rm p = if Sys.file_exists p then if Sys.is_directory p then (Sys.readdir p |> Array.iter (fun n -> rm (Filename.concat p n)); Unix.rmdir p) else Unix.unlink p in
      rm dir;
      Ok (Json_util.with_ok true (`Assoc [ ("destroyed", `String sid) ]))

let list runtime = `Assoc [ ("sessions", `List (List.map snd (State_store.all_sessions runtime))) ]

let newest_session_id runtime =
  let dir = Filename.concat runtime "sessions" in
  if not (Sys.file_exists dir && Sys.is_directory dir) then None
  else
    let cands =
      Sys.readdir dir |> Array.to_list
      |> List.filter_map (fun sid ->
             let p = State_store.session_state_path runtime sid in
             try
               let st = Unix.stat p in
               if st.Unix.st_kind = Unix.S_REG then Some (st.Unix.st_mtime, sid) else None
             with Unix.Unix_error _ -> None)
    in
    match List.sort (fun (ma, _) (mb, _) -> Stdlib.compare mb ma) cands with
    | (_, sid) :: _ -> Some sid
    | [] -> None
