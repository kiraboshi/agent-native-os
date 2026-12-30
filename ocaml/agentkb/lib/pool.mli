(** Connection pool over [pgx_eio]. One Eio switch owns the connections; a
    connection whose use raised is closed and discarded. *)

type t
type conn

val conn : conn -> Pgx_eio.t

(** [create ~net ~sw ~database_url ~size ~statement_timeout] parses a
    PostgreSQL URL ([postgresql://[user[:password]@][host][:port]/db[?host=/socket/dir]]).
    [statement_timeout] is a PostgreSQL interval string ("20s", "300s"). *)
val create :
  net:_ Eio.Net.t ->
  sw:Eio.Switch.t ->
  database_url:string ->
  size:int ->
  statement_timeout:string ->
  t

val with_conn : t -> (conn -> 'a) -> 'a

(** Take a connection out of the pool and keep it until [checkin]; used for
    the duration of a transaction. *)
val checkout : t -> conn

(** Return a connection taken with [checkout]. *)
val checkin : t -> conn -> unit

(** Mark a connection unusable; it is closed when returned. *)
val kill : t -> conn -> unit

val close : t -> unit

(** Parse a PostgreSQL connection URL into (host, port, user, password,
    database, unix socket dir). *)
val connect_args_of_url :
  database_url:string ->
  (string option * int option * string option * string option * string option * string option)
