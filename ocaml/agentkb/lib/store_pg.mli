(** PostgreSQL store: [Store_sig.S] over [pgx_eio] with one pool and one
    schema ([Config.schema]). Transactions are [READ COMMITTED] with explicit
    BEGIN/COMMIT/ROLLBACK; [with_tx] nests as a savepoint.

    SQLSTATE and driver failures raise [Store_sig.Pg_error "<sqlstate>: …"].
    Domain failures are [Err.t]:
    - missing rows: [Not_found] / [Unknown_base] / [Unknown_project];
    - [swap_generation] mismatch: [Conflict] with message starting "stale: ";
    - job lease lost: [Lease_lost];
    - [search_bm25] without a usable index: [Bm25_not_created] (callers fall
      back to [search_lexical]). *)

include Store_sig.S

val connect :
  net:_ Eio.Net.t ->
  sw:Eio.Switch.t ->
  database_url:string ->
  schema:string ->
  pool_size:int ->
  t

(** Run [sql] on [st]'s current connection (the pinned transaction
    connection inside [with_tx], a pooled connection otherwise). Raises
    [Store_sig.Pg_error] on SQLSTATE/driver errors. *)
val exec : t -> string -> Pgx.row list

(** Index name for one base and generation: [ix_kn_bm25t_<kb hex>_g<gen>]. *)
val bm25_index_name : string -> int -> string
