(** P2 session destroy with audit archival. *)

let archive_audit ~root ~sid =
  let runtime = Filename.concat root "runtime" in
  let path = State_store.session_audit_path runtime sid in
  let ts = int_of_float (Unix.gettimeofday () *. 1000.0) in
  let dest = Host_audit.archive_path ~runtime ~sid ~timestamp_ms:ts in
  State_store.rec_mkdir (Filename.dirname dest);
  match Host_audit.archive_if_present ~path ~dest with
  | None -> None
  | Some p -> Some p

let append_host_audit ~root ~sid ~archived =
  let runtime = Filename.concat root "runtime" in
  let path = Host_audit.audit_path runtime in
  State_store.rec_mkdir (Filename.dirname path);
  let oc = open_out_gen [ Open_creat; Open_append; Open_wronly; Open_text ] 0o600 path in
  let j = Session_teardown_contracts.destroy_event ~session:sid ~archived in
  output_string oc (Yojson.Safe.to_string j ^ "\n");
  close_out oc

let run ~root ~sid =
  let runtime = Filename.concat root "runtime" in
  match State_store.read_session runtime sid with
  | Error e -> Json_util.error "no_such_session" e
  | Ok _ ->
      ignore (Session_stop_service.run ~root ~sid);
      let archived = archive_audit ~root ~sid in
      append_host_audit ~root ~sid ~archived;
      (match Session_store.destroy ~runtime ~sid with _ -> ());
      Json_util.with_ok true (Session_teardown.destroy_result ~session_id:sid ~archived_audit:archived)
