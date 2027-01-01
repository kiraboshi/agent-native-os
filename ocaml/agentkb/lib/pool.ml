(** A small connection pool over [pgx_eio]. Each connection is an opaque
    [Pgx_eio.t]; [with_conn] lends one to the calling fibre and returns it
    afterwards. A connection whose use raised is closed and discarded, never
    returned to the pool. Connections are opened lazily, outside the pool
    mutex, so a slow connect never blocks other fibres. *)

type conn = { c : Pgx_eio.t; mutable healthy : bool }

let conn (c : conn) : Pgx_eio.t = c.c

type t = {
  open_conn : unit -> Pgx_eio.t;
  close_conn : Pgx_eio.t -> unit;
  idle : conn Queue.t;
  mutable total : int;
  capacity : int;
  mu : Eio.Mutex.t;
  cond : Eio.Condition.t;
  mutable closed : bool;
  statement_timeout : string;
}

let connect_args_of_url ~(database_url : string) :
    (string option * int option * string option * string option * string option * string option) =
  (* Returns (host, port, user, password, database, socket_dir). *)
  let host = ref None and port = ref None and user = ref None and password = ref None in
  let database = ref None and socket_dir = ref None in
  let set_param k v =
    match k with
    | "host" ->
        if v <> "" then
          if v.[0] = '/' then socket_dir := Some v else host := Some v
    | "port" -> port := int_of_string_opt v
    | "user" -> user := Some v
    | "password" -> password := Some v
    | "dbname" | "database" -> database := Some v
    | _ -> ()
  in
  let unescape s =
    let buf = Buffer.create (String.length s) in
    let n = String.length s in
    let hex c =
      if c >= '0' && c <= '9' then Some (Char.code c - 48)
      else if c >= 'a' && c <= 'f' then Some (Char.code c - 87)
      else if c >= 'A' && c <= 'F' then Some (Char.code c - 55)
      else None
    in
    let rec loop i =
      if i < n then
        if s.[i] = '%' && i + 2 < n then
          match (hex s.[i + 1], hex s.[i + 2]) with
          | Some a, Some b ->
              Buffer.add_char buf (Char.chr ((a * 16) + b));
              loop (i + 3)
          | _ ->
              Buffer.add_char buf s.[i];
              loop (i + 1)
        else (
          Buffer.add_char buf s.[i];
          loop (i + 1))
    in
    loop 0;
    Buffer.contents buf
  in
  let query part =
    List.iter
      (fun kv ->
        if kv <> "" then
          match String.index_opt kv '=' with
          | Some i ->
              set_param
                (String.lowercase_ascii (String.sub kv 0 i))
                (unescape (String.sub kv (i + 1) (String.length kv - i - 1)))
          | None -> ())
      (String.split_on_char '&' part)
  in
  let s = database_url in
  let rest =
    if String.starts_with ~prefix:"postgresql://" s then
      Some (String.sub s 13 (String.length s - 13))
    else if String.starts_with ~prefix:"postgres://" s then
      Some (String.sub s 11 (String.length s - 11))
    else None
  in
  (match rest with
  | None -> query s
  | Some r ->
      let pathq, q =
        match String.index_opt r '?' with
        | Some i -> (String.sub r 0 i, String.sub r (i + 1) (String.length r - i - 1))
        | None -> (r, "")
      in
      query q;
      let auth, path =
        match String.index_opt pathq '/' with
        | Some i -> (String.sub pathq 0 i, String.sub pathq i (String.length pathq - i))
        | None -> (pathq, "")
      in
      let userinfo, hostport =
        match String.rindex_opt auth '@' with
        | Some i -> (Some (String.sub auth 0 i), String.sub auth (i + 1) (String.length auth - i - 1))
        | None -> (None, auth)
      in
      (match userinfo with
      | Some ui -> (
          match String.index_opt ui ':' with
          | Some i ->
              user := Some (unescape (String.sub ui 0 i));
              password := Some (unescape (String.sub ui (i + 1) (String.length ui - i - 1)))
          | None -> user := Some (unescape ui))
      | None -> ());
      let first =
        match String.index_opt hostport ',' with
        | Some i -> String.sub hostport 0 i
        | None -> hostport
      in
      if first <> "" then
        if first.[0] = '[' then
          match String.index_opt first ']' with
          | Some i ->
              host := Some (String.sub first 1 (i - 1));
              if i + 1 < String.length first && first.[i + 1] = ':' then
                port := int_of_string_opt (String.sub first (i + 2) (String.length first - i - 2))
          | None -> host := Some first
        else (
          match String.index_opt first ':' with
          | Some i ->
              host := Some (String.sub first 0 i);
              port := int_of_string_opt (String.sub first (i + 1) (String.length first - i - 1))
          | None -> host := Some first);
      let db = if String.length path > 1 then String.sub path 1 (String.length path - 1) else "" in
      if db <> "" then database := Some (unescape db));
  (!host, !port, !user, !password, !database, !socket_dir)

(** Create a pool. Connections are opened lazily on demand up to [size];
    each connection gets [statement_timeout] (e.g. ["20s"], ["300s"]). *)
let create ~net ~sw ~database_url ~size ~statement_timeout : t =
  let host, port, user, password, database, socket_dir = connect_args_of_url ~database_url in
  let open_conn () =
    Pgx_eio.connect ~net ~sw ?host ?port ?user ?password ?database
      ?unix_domain_socket_dir:socket_dir ()
  in
  let close_conn c =
    try Pgx_eio.close c with
    | _ -> ()
  in
  {
    open_conn;
    close_conn;
    idle = Queue.create ();
    total = 0;
    capacity = max 1 size;
    mu = Eio.Mutex.create ();
    cond = Eio.Condition.create ();
    closed = false;
    statement_timeout;
  }

(** Run pure state updates under [p.mu] without [use_rw]: [use_rw] marks the
    mutex [Poisoned] on any exception (including cancellation). [lock] +
    [Fun.protect unlock] always releases [p.mu] and never poisons it.
    [fn] must not perform I/O or yield. *)
let with_mu (p : t) (fn : unit -> 'a) : 'a =
  Eio.Mutex.lock p.mu;
  Fun.protect ~finally:(fun () -> Eio.Mutex.unlock p.mu) fn

(** Best-effort socket close outside the pool mutex, shielded from
    cancellation so cleanup on a cancelled fibre always completes. *)
let safe_close_conn (p : t) (c : Pgx_eio.t) : unit =
  Eio.Cancel.protect (fun () -> try p.close_conn c with _ -> ())

let release_slot (p : t) =
  with_mu p (fun () ->
      if p.total > 0 then p.total <- p.total - 1;
      Eio.Condition.broadcast p.cond)

(** Escape single quotes for the SET statement_timeout string literal. *)
let sql_literal (s : string) : string =
  "'" ^ String.concat "''" (String.split_on_char '\'' s) ^ "'"

(** Open and initialise a connection after reserving a slot in [p.total].
    [p.mu] is NOT held. Any failure releases the slot and closes the socket. *)
let open_slot (p : t) : conn =
  match p.open_conn () with
  | exception e ->
      let bt = Printexc.get_raw_backtrace () in
      Eio.Cancel.protect (fun () -> release_slot p);
      Printexc.raise_with_backtrace e bt
  | c ->
      (try
         Eio.Cancel.protect (fun () ->
             Pgx_eio.execute_unit c ("SET statement_timeout = " ^ sql_literal p.statement_timeout));
         { c; healthy = true }
       with exn ->
         let bt = Printexc.get_raw_backtrace () in
         Eio.Cancel.protect (fun () ->
             safe_close_conn p c;
             release_slot p);
         Printexc.raise_with_backtrace exn bt)

(** Acquire a connection: an idle one, or a fresh one within capacity, else
    wait for a returned connection. Waits with [Condition.await] so [p.mu]
    is released while suspended; cancellation never poisons [p.mu] and
    never leaves [p.mu] held by a sleeping fibre. *)
let acquire (p : t) : conn =
  let rec loop () =
    let decision =
      with_mu p (fun () ->
          if p.closed then `Closed
          else
            match Queue.take_opt p.idle with
            | Some c -> `Idle c
            | None ->
                if p.total < p.capacity then (
                  p.total <- p.total + 1;
                  `Open)
                else `Wait)
    in
    match decision with
    | `Idle c -> c
    | `Closed -> failwith "pool closed"
    | `Wait ->
        (* Condition.await unlocks p.mu while suspended and re-locks it before
           returning or raising (including on cancellation). *)
        Eio.Mutex.lock p.mu;
        (try
           while p.total >= p.capacity && Queue.is_empty p.idle && not p.closed do
             Eio.Condition.await p.cond p.mu
           done;
           Eio.Mutex.unlock p.mu
         with exn ->
           Eio.Mutex.unlock p.mu;
           raise exn);
        loop ()
    | `Open -> open_slot p
  in
  loop ()

(** Take a connection out of the pool and keep it until [checkin] (used for
    the duration of a transaction, which may span several [with_conn]
    calls). *)
let checkout (p : t) : conn = acquire p

(** Return a connection taken with [checkout]. Unhealthy connections (or
    ones returned after close) are closed outside [p.mu] and never reused. *)
let checkin (p : t) (c : conn) : unit =
  Eio.Cancel.protect (fun () ->
      let keep =
        with_mu p (fun () ->
            if c.healthy && not p.closed then (
              Queue.push c p.idle;
              Eio.Condition.broadcast p.cond;
              true)
            else (
              if p.total > 0 then p.total <- p.total - 1;
              Eio.Condition.broadcast p.cond;
              false))
      in
      if not keep then safe_close_conn p c.c)

(** Run [f] with a connection. The connection is returned to the pool when
    [f] returns normally; if [f] raises, the connection is closed (its
    transaction state is unknown). *)
let with_conn (p : t) (f : conn -> 'a) : 'a =
  let c = acquire p in
  match f c with
  | v ->
      checkin p c;
      v
  | exception e ->
      let bt = Printexc.get_raw_backtrace () in
      c.healthy <- false;
      checkin p c;
      Printexc.raise_with_backtrace e bt

(** Mark a connection unusable (e.g. a failed ROLLBACK); it is closed and
    discarded by [checkin] (never returned to [idle]). *)
let kill (_p : t) (c : conn) : unit = c.healthy <- false

(** Close all idle connections and refuse new ones; wakes all waiters.
    Connections still checked out are closed when returned. Idempotent. *)
let close (p : t) : unit =
  Eio.Cancel.protect (fun () ->
      let idle_list =
        with_mu p (fun () ->
            if p.closed then []
            else (
              p.closed <- true;
              let count = Queue.length p.idle in
              let acc = ref [] in
              Queue.iter (fun c -> acc := c :: !acc) p.idle;
              Queue.clear p.idle;
              p.total <- max 0 (p.total - count);
              Eio.Condition.broadcast p.cond;
              !acc))
      in
      List.iter (fun c -> safe_close_conn p c.c) idle_list)
