(** HTTP JSON API for the knowledge service (spec §2.4, §5.1).

    This module owns everything transport-level: routing, authentication,
    body/header limits, the handler timeout, the [kb_error] envelope and one
    log line per request. It knows nothing about the store: the service is
    reached through the [Api.t] record of closures below, so the integrator
    wires [Service] to it in one adapter and tests use a fake.

    Design notes:
    - Every endpoint handler receives the caller's principal and the already
      validated [Arg.t]; result envelopes (class/authority/ref/contentRef/base/
      generation) are produced by the service and passed through verbatim.
    - Validation is strict: query parameters and JSON body fields are checked
      against a property table; unknown/ill-typed/out-of-range/missing values
      are named errors ([Err.code]), never coerced or defaulted. *)

(** {1 The service boundary} *)

(** A validated argument value. The validator never coerces: an HTTP query
    string [limit=10] and an MCP JSON number [10] both become [Int 10], and
    [limit=abc] or ["10"] is a [Wrong_type] error. *)
module Arg : sig
  type t =
    | Str of string
    | Int of int
    | Bool of bool
    | Str_list of string list

  val string : string -> t -> (string, Err.t) result
  val int : string -> t -> (int, Err.t) result
  val bool : string -> t -> (bool, Err.t) result
  val string_list : string -> t -> (string list, Err.t) result
end

(** The authenticated caller handed to every API function: the token record
    (capabilities, project scope, memory owner) and its principal. *)
type ctx = { token : Store_sig.token; principal : Store_sig.principal }

(** What the transport learns about the caller before routing. *)
type auth =
  | Anonymous
  | Bearer of { token : string; ctx : ctx }

module Api : sig
  (** [authenticate raw] resolves the bearer token (the raw [sk-kb-…] string,
      without the [Bearer] prefix). Unknown or revoked/expired tokens are
      [Err] values ([Unknown_key], [Key_revoked]). [health] reports process
      health for [GET /kb/health] and the CLI [doctor]; never secrets. *)
  type t = {
    authenticate : string -> (ctx, Err.t) result;
    health : unit -> (Yojson.Safe.t, Err.t) result;
    (* ---- read endpoints (§5.1.1) ---- *)
    list_bases : ctx:ctx -> unit -> (Yojson.Safe.t, Err.t) result;
    get_base : ctx:ctx -> kb:string -> (Yojson.Safe.t, Err.t) result;
    pages_list :
      ctx:ctx -> kb:string -> path:string option ->
      limit:int option -> offset:int option -> (Yojson.Safe.t, Err.t) result;
    read_page :
      ctx:ctx -> kb:string -> path:string ->
      max_bytes:int option -> (Yojson.Safe.t, Err.t) result;
    read_ref :
      ctx:ctx -> ref_ :string -> max_bytes:int option ->
      (Yojson.Safe.t, Err.t) result;
    search :
      ctx:ctx -> kb:string -> q:string -> limit:int option ->
      project:string option -> engine:string option -> origin:string option ->
      (Yojson.Safe.t, Err.t) result;
    search_all :
      ctx:ctx -> q:string -> limit:int option ->
      per_kb_limit:int option -> boundary_type:string option ->
      source_mode:string option -> project:string option -> engine:string option ->
      origin:string option -> (Yojson.Safe.t, Err.t) result;
    discovery :
      ctx:ctx -> kb:string -> refresh:bool -> reindex:bool ->
      (Yojson.Safe.t, Err.t) result;
    discovery_all :
      ctx:ctx -> boundary_type:string option ->
      source_mode:string option -> refresh:bool -> (Yojson.Safe.t, Err.t) result;
    page_links :
      ctx:ctx -> kb:string -> path:string -> resolve:bool ->
      (Yojson.Safe.t, Err.t) result;
    links_ref :
      ctx:ctx -> ref_ :string -> resolve:bool ->
      (Yojson.Safe.t, Err.t) result;
    hypertext_ref :
      ctx:ctx -> ref_ :string -> (Yojson.Safe.t, Err.t) result;
    backlinks_ref :
      ctx:ctx -> ref_ :string -> limit:int option ->
      (Yojson.Safe.t, Err.t) result;
    entrypoints :
      ctx:ctx -> kb:string -> limit:int option ->
      (Yojson.Safe.t, Err.t) result;
    unresolved :
      ctx:ctx -> kb:string -> limit:int option ->
      (Yojson.Safe.t, Err.t) result;
    graph :
      ctx:ctx -> kb:string -> type_:string option ->
      (Yojson.Safe.t, Err.t) result;
    write_page :
      ctx:ctx -> kb:string -> page:string -> content:string ->
      (Yojson.Safe.t, Err.t) result;
    status : ctx:ctx -> unit -> (Yojson.Safe.t, Err.t) result;
    projects_list :
      ctx:ctx -> unit -> (Yojson.Safe.t, Err.t) result;
    project_register :
      ctx:ctx -> root:string -> name:string option ->
      ref_ :string option -> path:string option -> description:string option ->
      (Yojson.Safe.t, Err.t) result;
    project_remove :
      ctx:ctx -> id:string -> (Yojson.Safe.t, Err.t) result;
    base_remove :
      ctx:ctx -> kb:string -> (Yojson.Safe.t, Err.t) result;
    sync :
      ctx:ctx -> kb:string -> force:bool ->
      (Yojson.Safe.t, Err.t) result;
    rebuild :
      ctx:ctx -> kb:string -> extractor_version:string option ->
      reason:string option -> (Yojson.Safe.t, Err.t) result;
    generations :
      ctx:ctx -> kb:string -> (Yojson.Safe.t, Err.t) result;
    jobs :
      ctx:ctx -> limit:int option -> status:string option ->
      (Yojson.Safe.t, Err.t) result;
    content_resolve :
      ctx:ctx -> kb:string -> path:string ->
      revision:string option -> (Yojson.Safe.t, Err.t) result;
    memory_sync : ctx:ctx -> unit -> (Yojson.Safe.t, Err.t) result;
    memory_wake :
      ctx:ctx -> project:string option -> cwd:string option ->
      max_lines:int option -> max_bytes:int option ->
      verbatim_lines:int option -> (Yojson.Safe.t, Err.t) result;
  }
end

(** {1 Strict validation} *)

module Val : sig
  type kind =
    | K_string
    | K_int of int * int
    | K_bool
    | K_string_list

  type prop = {
    name : string;
    kind : kind;
    required : bool;
    enum : string list option;
    max_len : int option;
  }

  val string : ?enum:string list -> ?required:bool -> ?max_len:int -> string -> prop
  val int : ?required:bool -> min:int -> max:int -> string -> prop
  val bool : ?required:bool -> string -> prop
  val string_list : ?required:bool -> string -> prop

  (** Check a JSON object (MCP tool arguments, HTTP JSON body) against [props].
      Unknown keys, wrong types, enum misses, out-of-range integers, empty
      required strings and over-long strings are named [Err] errors. Missing
      optional keys are absent from the result. *)
  val json :
    where:string -> props:prop list -> Yojson.Safe.t ->
    ((string * Arg.t) list, Err.t) result

  (** Check a decoded query string (form-urlencoded) against [props]. Every
      value arrives as a string; integers must be plain decimal integers
      ([^-?[0-9]+$]) within range and booleans must be [true] or [false].
      Repeated keys are an error; an empty required value is
      [Missing_required]. *)
  val query :
    where:string -> props:prop list -> string ->
    ((string * Arg.t) list, Err.t) result
end

(** {1 Request handling (pure, testable)} *)

type request = {
  meth : [ `GET | `POST | `DELETE | `OTHER of string ];
  path : string;                (** percent-decoded, no query *)
  query : string;               (** raw query string, "" when absent *)
  authorization : string option; (** raw [Authorization] header *)
  body : string;
}

type response = {
  status : int;
  body : Yojson.Safe.t;
}

type meta = {
  api : Api.t;
  version : string;              (** service version reported by health/MCP *)
  health : unit -> (Yojson.Safe.t, Err.t) result;
  allowed_origins : string list; (** CORS; empty = no CORS header *)
}

(** Handle one HTTP request against [meta]. Never raises on a bad request:
    every failure becomes an [Err.t] envelope with [Err.status_of]. *)
val handle : meta -> request -> response

(** Install the streamable-http MCP handler ([POST /kb/mcp]); [Mcp] does
    this at module initialization. *)
val set_mcp_handler :
  (meta:meta -> auth:auth -> body:string -> response) -> unit

(** {1 Server} *)

type server_config = {
  bind : string;   (** Unix socket path, or "tcp:127.0.0.1:PORT" *)
  sock_mode : int; (** Unix socket mode, default 0o660 *)
  cors_origins : string list;
}

val default_sock_mode : int

(** Bind the listener (Unix socket or loopback TCP). *)
val listen :
  sw:Eio.Switch.t ->
  [> 'tag Eio.Net.ty ] Eio.Resource.t ->
  server_config ->
  'tag Eio.Net.listening_socket_ty Eio.Resource.t

(** Serve HTTP on [socket] until [stop] resolves. Uses cohttp-eio
    [Server.make_response_action] with the request limits of §2.4.1:
    body ≤ 64 KiB, header block ≤ 16 KiB. [clock] drives the latency log and
    the per-request timeout ([request_timeout], else
    [AGENTKB_HANDLER_TIMEOUT_SECONDS], else [handler_timeout_seconds] = 20s;
    on expiry the client gets HTTP 503 [unreachable] and the handler fibre is
    cancelled). [max_connections] (default [default_max_connections] = 256)
    bounds concurrent connections so socket fds stay bounded. *)
val serve :
  ?stop:unit Eio.Promise.t ->
  ?clock:_ Eio.Time.clock ->
  ?request_timeout:float ->
  ?max_connections:int ->
  meta -> [> [> `Generic ] Eio.Net.listening_socket_ty ] Eio.Resource.t -> unit

(** Parse the [bind] configuration value. *)
val listen_address : string -> [ `Unix of string | `Tcp of string * int ]

val max_body_bytes : int
val max_header_bytes : int
val handler_timeout_seconds : float
val default_max_connections : int
