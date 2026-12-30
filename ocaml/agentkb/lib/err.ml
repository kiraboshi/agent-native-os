(** Named errors. One closed variant; the HTTP layer maps codes to statuses. *)

type code =
  | Unknown_field
  | Wrong_type
  | Out_of_range
  | Missing_required
  | Bad_ref
  | Query_syntax
  | Unknown_base
  | Unknown_kind
  | Unknown_project
  | Ambiguous_project
  | Ambiguous_prefix
  | Ambiguous_thread
  | Not_found
  | Untracked_only
  | Revision_not_found
  | Out_of_scope
  | Remote_unavailable
  | Superseded of string
  | Unavailable
  | Record_not_served
  | Renamed of string
  | Forbidden
  | Memory_not_permitted
  | Capability_required of string
  | Missing_key
  | Unknown_key
  | Key_revoked
  | Read_only
  | Conflict
  | Body_too_large
  | Base_not_ready
  | Rate_limited
  | Unreachable
  | Invalid_row of string
  | Invalid_argument of string
  | Lease_lost
  | Disk_headroom of string
  | Schema_version of string
  | Bm25_missing
  | Bm25_preload
  | Bm25_not_created
  | Bm25_access_method
  | Schema_owner
  | Pg_version
  | Internal

type t = { code : code; message : string }

let make code message = { code; message }

let code_name = function
  | Unknown_field -> "unknown_field"
  | Wrong_type -> "wrong_type"
  | Out_of_range -> "out_of_range"
  | Missing_required -> "missing_required"
  | Bad_ref -> "bad_ref"
  | Query_syntax -> "query_syntax"
  | Unknown_base -> "unknown_base"
  | Unknown_kind -> "unknown_kind"
  | Unknown_project -> "unknown_project"
  | Ambiguous_project -> "ambiguous_project"
  | Ambiguous_prefix -> "ambiguous_prefix"
  | Ambiguous_thread -> "ambiguous_thread"
  | Not_found -> "not_found"
  | Untracked_only -> "untracked_only"
  | Revision_not_found -> "revision_not_found"
  | Out_of_scope -> "out_of_scope"
  | Remote_unavailable -> "remote_unavailable"
  | Superseded _ -> "superseded"
  | Unavailable -> "unavailable"
  | Record_not_served -> "record_not_served"
  | Renamed _ -> "renamed"
  | Forbidden -> "forbidden"
  | Memory_not_permitted -> "memory_not_permitted"
  | Capability_required _ -> "capability_required"
  | Missing_key -> "missing_key"
  | Unknown_key -> "unknown_key"
  | Key_revoked -> "key_revoked"
  | Read_only -> "read_only"
  | Conflict -> "conflict"
  | Body_too_large -> "body_too_large"
  | Base_not_ready -> "base_not_ready"
  | Rate_limited -> "rate_limited"
  | Unreachable -> "unreachable"
  | Invalid_row _ -> "invalid_row"
  | Invalid_argument _ -> "invalid_argument"
  | Lease_lost -> "lease_lost"
  | Disk_headroom _ -> "disk_headroom"
  | Schema_version _ -> "schema_version"
  | Bm25_missing -> "bm25-missing"
  | Bm25_preload -> "bm25-preload"
  | Bm25_not_created -> "bm25-not-created"
  | Bm25_access_method -> "bm25-access-method"
  | Schema_owner -> "schema-owner"
  | Pg_version -> "pg-version"
  | Internal -> "internal"

(** HTTP status for a code (spec §5.1.2). *)
let status_of = function
  | Unknown_field | Wrong_type | Out_of_range | Missing_required | Bad_ref
  | Query_syntax ->
      400
  | Missing_key | Unknown_key | Key_revoked -> 401
  | Forbidden | Memory_not_permitted | Capability_required _ | Remote_unavailable
    ->
      403
  | Unknown_base | Unknown_kind | Unknown_project | Not_found
  | Revision_not_found | Record_not_served | Ambiguous_thread ->
      404
  | Superseded _ | Read_only | Conflict | Ambiguous_project | Ambiguous_prefix
  | Renamed _ | Untracked_only | Out_of_scope ->
      409
  | Body_too_large -> 413
  | Base_not_ready -> 422
  | Rate_limited -> 429
  | Unreachable | Lease_lost | Disk_headroom _ -> 503
  | Invalid_row _ | Invalid_argument _ | Schema_version _ | Bm25_missing
  | Bm25_preload | Bm25_not_created | Bm25_access_method | Schema_owner
  | Pg_version | Unavailable | Internal ->
      500

let to_json (e : t) : Yojson.Safe.t =
  `Assoc
    [
      ( "error",
        `Assoc
          [
            ("message", `String e.message);
            ("type", `String "kb_error");
            ("code", `String (code_name e.code));
          ] );
    ]

let pp fmt (e : t) = Format.fprintf fmt "%s: %s" (code_name e.code) e.message
