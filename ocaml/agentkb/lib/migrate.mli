(** Embedded schema migrations for the [agentos_knowledge] schema.

    [steps] is an ordered list of [(version, sql statements)]. v1 is the
    consolidated fresh schema: the 15 Decodex [knowledge_*] tables with the
    generation column and the v3 unique keys, plus the OS registry tables
    ([knowledge_project], [knowledge_principal], [knowledge_token],
    [knowledge_memory_grant], [knowledge_source_root], [knowledge_remote]).
    The v1 statements stamp [schema_meta.schema_version = 1]. *)

type step = { version : int; statements : string list }

val supported_version : int

(** Quote an identifier for SQL (["x"] with doubled double quotes). *)
val qi : string -> string

(** Schema-qualified, quoted table name. *)
val tbl : schema:string -> string -> string

(** SQL string literal of a schema name. *)
val schema_literal : string -> string

(** Advisory lock key for schema DDL (seed 0). *)
val schema_lock_key : schema:string -> string

(** Advisory lock key for one base's generation swap. *)
val base_lock_key : string -> string

(** Statement stamping the supported schema version. *)
val stamp_sql : string -> string

(** All migration steps for [schema]. *)
val steps : string -> step list

(** Steps with [version > from_version]. *)
val steps_after : string -> from_version:int -> step list

(** Parse the stamped version value. *)
val parse_version : string -> (int, Err.t) result

(** [plan ~stamped] says whether a migration is needed; a newer version than
    [supported_version] is [Error (Schema_version …)]. *)
val plan : stamped:int option -> ([ `Migrate | `Up_to_date ], Err.t) result
