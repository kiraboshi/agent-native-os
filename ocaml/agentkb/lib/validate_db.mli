(** Startup validation of the PostgreSQL environment (SPEC §2.6).

    [validate] checks, in order: the server is PostgreSQL 17+
    ([Pg_version]); [pg_textsearch] is available ([Bm25_missing]), listed in
    [shared_preload_libraries] ([Bm25_preload]), created in this database
    ([Bm25_not_created]) and its [bm25] access method is registered
    ([Bm25_access_method]); the schema (if it exists) is owned by
    [current_user] ([Schema_owner]); and the schema is not newer than this
    binary ([Schema_version]). It then migrates the schema to the current
    version and returns a report. *)

type check = { name : string; ok : bool; detail : string }

type report = { checks : check list; schema_version : int }

val validate :
  net:_ Eio.Net.t ->
  sw:Eio.Switch.t ->
  database_url:string ->
  schema:string ->
  (report, Err.t) result
