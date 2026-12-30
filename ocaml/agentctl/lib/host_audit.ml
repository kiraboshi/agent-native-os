(** Pure host audit path and archive naming contracts. *)

let audit_path runtime = Filename.concat (Filename.concat runtime "audit") "audit.jsonl"
let archive_dir runtime = Filename.concat (Filename.concat runtime "audit") "archive"
let archive_name ~sid ~timestamp_ms = Printf.sprintf "%s-%d.jsonl" sid timestamp_ms
let archive_path ~runtime ~sid ~timestamp_ms = Filename.concat (archive_dir runtime) (archive_name ~sid ~timestamp_ms)

let verify_result ~path ~ok ~records ~legacy_records ~chained_records ~first_bad_seq ~reason ~last_hash =
  `Assoc
    [
      ("path", `String path);
      ("ok", `Bool ok);
      ("records", `Int records);
      ("legacy_records", `Int legacy_records);
      ("chained_records", `Int chained_records);
      ("first_bad_seq", match first_bad_seq with Some i -> `Int i | None -> `Null);
      ("reason", match reason with Some s -> `String s | None -> `Null);
      ("last_hash", match last_hash with Some s -> `String s | None -> `Null);
    ]

let missing_result path = verify_result ~path ~ok:false ~records:0 ~legacy_records:0 ~chained_records:0 ~first_bad_seq:None ~reason:(Some "audit log does not exist") ~last_hash:None

let archive_copy src dst = State_store.copy_file src dst

let archive_if_present ~path ~dest =
  if Sys.file_exists path then (archive_copy path dest; Some dest) else None
