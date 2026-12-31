(** Audit-chain append and cell-record persistence helpers. *)

let read_lines path =
  try
    let ic = open_in path in
    let rec loop acc = match input_line ic with line -> loop (line :: acc) | exception End_of_file -> close_in ic; List.rev acc in
    loop []
  with Sys_error _ -> []

let now_iso () = Json_util.now_iso ()

let canonical_without_hash rec_ =
  match rec_ with
  | `Assoc f -> `Assoc (List.filter (fun (k, _) -> k <> "hash") f)
  | _ -> rec_

let append ?(genesis = "") path (record : Yojson.Safe.t) =
  State_store.rec_mkdir (Filename.dirname path);
  let lock_path = path ^ ".lock" in
  let lock_fd = Unix.openfile lock_path [ Unix.O_WRONLY; Unix.O_CREAT ] 0o600 in
  Unix.lockf lock_fd Unix.F_LOCK 0;
  let last = List.rev (read_lines path |> List.filter (fun l -> String.trim l <> "")) |> function h :: _ -> Some h | [] -> None in
  let seq, prev =
    match last with
    | Some line -> (match Yojson.Safe.from_string line with `Assoc f -> (match List.assoc_opt "seq" f with Some (`Int i) -> (i + 1, Json_util.string_default "hash" (`Assoc f) "") | _ -> (1, genesis)) | _ -> (1, genesis))
    | None -> (1, genesis)
  in
  let fields = match record with `Assoc f -> List.filter (fun (k, _) -> k <> "seq" && k <> "prev_hash" && k <> "hash") f | _ -> [] in
  let rec_ = `Assoc (fields @ [ ("seq", `Int seq); ("prev_hash", `String prev) ]) in
  let hash = Digestif.SHA256.(to_hex (digest_string (Json_util.canonical_json rec_))) in
  let rec_ = match rec_ with `Assoc f -> `Assoc (f @ [ ("hash", `String hash) ]) | _ -> rec_ in
  let fd = Unix.openfile path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_APPEND ] 0o600 in
  let payload = Bytes.of_string (Yojson.Safe.to_string rec_ ^ "\n") in
  ignore (Unix.write fd payload 0 (Bytes.length payload));
  Unix.fsync fd;
  Unix.close fd;
  Unix.chmod path 0o600;
  Unix.close lock_fd;
  rec_

let append_cell root cell_id ~action ~detail =
  let rec_ =
    `Assoc
      [
        ("cell_id", `String cell_id);
        ("ts", `String (now_iso ()));
        ("actor", `String "cell-controller");
        ("action", `String action);
        ("detail", detail);
      ]
  in
  let appended = append (State_store.cell_audit_path root cell_id) rec_ in
  let runtime = Paths.runtime_of_root root in
  (try ignore (Mirror_store.append_mirror_record ~root ~runtime ~cid:cell_id ~cell_rec:appended)
   with _ -> ());
  appended

let append_comms root cell_id ~action ~detail =
  let path = Filename.concat (Filename.concat (Filename.concat (State_store.cell_dir root cell_id) "comms") "audit") "comms.jsonl" in
  let rec_ =
    `Assoc
      [
        ("cell_id", `String cell_id);
        ("ts", `String (now_iso ()));
        ("actor", `String "cell-controller");
        ("action", `String action);
        ("detail", detail);
      ]
  in
  append path rec_

(** Python `Session.audit.event` parity: chained record with flat fields
    ({ts,event,action,actor,session,...fields}), written to the session audit
    log and mirrored to the host-scoped audit chain. *)
let append_session root sid ~event ?(actor = "controller") fields =
  let runtime = Paths.runtime_of_root root in
  let path = State_store.session_audit_path runtime sid in
  let host = Host_audit.audit_path runtime in
  let rec_ =
    `Assoc
      (("ts", `String (now_iso ()))
      :: ("event", `String event)
      :: ("action", `String event)
      :: ("actor", `String actor)
      :: ("session", `String sid)
      :: fields)
  in
  let appended = append ~genesis:Audit.genesis_hash path rec_ in
  (try ignore (append ~genesis:Audit.genesis_hash host rec_) with _ -> ());
  appended

(** Same as [append_session] for a session record whose detail was already
    captured as a [`Assoc] list; fields are flattened like Python's event(). *)
let append_session_detail root sid ~event detail =
  let fields = match detail with `Assoc f -> List.filter (fun (k, _) -> k <> "session" && k <> "ts" && k <> "event" && k <> "action" && k <> "actor") f | _ -> [] in
  append_session root sid ~event fields
