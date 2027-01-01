(** The knowledge service core (spec §1.2, §4, §5): bases and projects,
    generations (rebuild, validate, atomic swap), search (one base and the
    federated search), reads (page, ref, content-pinned refs, memory turns),
    links/backlinks/hypertext/entrypoints/unresolved/graph/discovery,
    content ledger resolution, status.

    The service is a functor over [Store_sig.S]: the fake store in tests and
    PostgreSQL in production implement the same contract. Every operation
    returns [result] with a named [Err.t]; nothing raises for an expected
    failure.

    Authorization is explicit: the caller passes the verified token
    ([Store_sig.token]) to every function that reads data, and the service
    checks the capability and the project/memory scope. Memory bases require
    the [Memory] capability and a memory owner (the token's [memory_owner]
    equals the base owner, or an explicit [grant_memory]). *)

(** {1 Limits} *)

val fresh_interval_seconds : float
(** K9: a library base syncs at most once per minute unless forced. *)

val search_default : int
val search_max : int
val search_all_default : int
val search_all_default_memory : int
val per_kb_default : int
val per_kb_default_memory : int
val per_kb_max : int
val read_default_bytes : int
val read_min_bytes : int
val read_max_bytes : int
val graph_max_concepts : int
val graph_max_edges : int
val entrypoints_default : int
val entrypoints_max : int
val unresolved_default : int
val unresolved_max : int
val pages_default : int
val pages_max : int
val rebuild_batch_pages : int
val retire_grace_seconds : float

(** {1 Handle} *)

module Make (S : Store_sig.S) : sig
  type store = S.t
  type t

  (** [make ~store ~config ~now ()]: a handle. [now] is the wall clock in
      epoch seconds (injected for tests). *)
  val make : store:S.t -> config:Config.t -> now:(unit -> float) -> unit -> t

  val store : t -> S.t
  val config : t -> Config.t
  val now : t -> float
  val with_store : t -> S.t -> t
  (** The same handle (same config and clock, same freshness cache) over
      another store value; the store functor's transaction handle. *)

  (** {2 Authentication} *)

  (** Verify a raw bearer ([sk-kb-…]) and load its principal. Unknown or
      revoked token → [Err.Unknown_key] / [Err.Key_revoked]; a token whose
      principal row is missing → [Err.Forbidden]. *)
  val authenticate : t -> string -> (Store_sig.token * Store_sig.principal, Err.t) result

  (** {2 Bases and projects} *)

  val register_project :
    t -> token:Store_sig.token -> root:string -> name:string option ->
    ref_:string option -> path:string option -> description:string option ->
    (Yojson.Safe.t, Err.t) result
  (** Register a project (needs [Admin_register]): the root must be a Git
      checkout; creates the project, the library base [<slug>] (git, shared)
      and the memory base [<slug>-sessions] (session, personal, owned by the
      caller's human owner). Returns [{project, base, memoryBase}]. *)

  val list_projects : t -> token:Store_sig.token -> (Yojson.Safe.t, Err.t) result
  val remove_project : t -> token:Store_sig.token -> id:string -> (Yojson.Safe.t, Err.t) result
  (** Mark a project and its bases removed; refused ([Err.Conflict]) while an
      open job exists for one of its bases. *)

  val list_bases : t -> token:Store_sig.token -> (Yojson.Safe.t, Err.t) result
  (** Library bases, plus the memory bases the token may read. *)

  val remove_base : t -> token:Store_sig.token -> kb:string -> (Yojson.Safe.t, Err.t) result
  (** Retire one base (needs [Admin_register]): sets [removed_at] and
      [source_status = "removed"]; it is hidden from lists and denied for
      reads. Its rows and the content ledger stay. *)

  val get_base : t -> token:Store_sig.token -> kb:string -> (Yojson.Safe.t, Err.t) result
  (** The base manifest ([KbManifest] shape + [class], [authority], [base],
      [generation]). *)

  val generations : t -> token:Store_sig.token -> kb:string -> (Yojson.Safe.t, Err.t) result

  (** {2 Library sync and generations} *)

  val sync_library : t -> token:Store_sig.token -> kb:string -> force:bool ->
    (Yojson.Safe.t, Err.t) result
  (** Incremental sync of a library base from Git into its active generation.
      Freshness guard: at most once per base per [fresh_interval_seconds]
      unless [force]. Returns [{knowledgeBase, synced, revision, result?}]. *)

  val rebuild_generation :
    t -> kb:string -> ?extractor_version:string -> ?reason:string ->
    ?on_progress:(Yojson.Safe.t -> unit) -> unit -> (Yojson.Safe.t, Err.t) result
  (** Full rebuild beside the active generation: N+1 Building → materialize →
      Validating → validate → swap (Active, previous Retired). A stale swap
      (revision moved or active pointer moved) leaves the generation Failed
      and returns [Err.Conflict]. *)

  val validate_generation : t -> base:Store_sig.base -> generation:int ->
    previous:int option -> expected_pages:int -> (Yojson.Safe.t, Err.t) result
  val retire_generations : t -> ?name:string -> unit -> (Yojson.Safe.t, Err.t) result
  (** Drop retired generations past the grace period and failed ones (never
      the active generation). *)

  (** {2 Search} *)

  (** Metadata filters for memory turns (project / engine / origin). *)
  type turn_filter = {
    f_project : string option;
    f_engine : string option;
    f_origin : string option;
  }

  val no_turn_filter : turn_filter

  val search_one :
    t -> token:Store_sig.token -> kb:string -> query:string -> limit:int ->
    ?filter:turn_filter -> unit -> (Yojson.Safe.t, Err.t) result
  (** [{query, total, backend, results:[SearchHit]}] from the active
      generation. Memory bases need the [Memory] capability and the memory
      owner. *)

  val search_all :
    t -> token:Store_sig.token -> query:string -> limit:int ->
    per_kb_limit:int -> boundary_type:string option -> source_mode:string option ->
    ?filter:turn_filter -> unit -> (Yojson.Safe.t, Err.t) result
  (** Federated search: shared libraries by default; memory only when asked
      ([boundaryType=personal] or [sourceMode=session]) and never when
      [shared]/[git] is also given; round-robin by per-base rank;
      [partialFailures] names bases that failed or are not ready. *)

  (** {2 Reads} *)

  val read_page : t -> token:Store_sig.token -> kb:string -> path:string ->
    max_bytes:int option -> (Yojson.Safe.t, Err.t) result
  val read_ref : t -> token:Store_sig.token -> ref_:string -> max_bytes:int option ->
    (Yojson.Safe.t, Err.t) result
  (** Knowledge refs, pinned refs ([Err.Superseded] naming the current
      address), memory turn refs (with [previous]/[next]) and bare
      [thread:<id>] (the thread's turns). *)

  val pages_list : t -> token:Store_sig.token -> kb:string -> path:string option ->
    limit:int option -> offset:int option -> (Yojson.Safe.t, Err.t) result
  (** One directory level, directories first, [limit] default 300. *)

  (** {2 Graph, hypertext, discovery} *)

  val links : t -> token:Store_sig.token -> kb:string -> path:string -> resolve:bool ->
    (Yojson.Safe.t, Err.t) result
  val hypertext : t -> token:Store_sig.token -> kb:string -> path:string ->
    (Yojson.Safe.t, Err.t) result
  val backlinks : t -> token:Store_sig.token -> kb:string -> path:string ->
    limit:int option -> (Yojson.Safe.t, Err.t) result
  val entrypoints : t -> token:Store_sig.token -> kb:string -> limit:int option ->
    (Yojson.Safe.t, Err.t) result
  val unresolved : t -> token:Store_sig.token -> kb:string -> limit:int option ->
    (Yojson.Safe.t, Err.t) result
  val graph : t -> token:Store_sig.token -> kb:string -> type_:string option ->
    (Yojson.Safe.t, Err.t) result
  val discovery : t -> token:Store_sig.token -> kb:string -> refresh:bool ->
    reindex:bool -> (Yojson.Safe.t, Err.t) result
  val discovery_all : t -> token:Store_sig.token -> boundary_type:string option ->
    source_mode:string option -> refresh:bool -> (Yojson.Safe.t, Err.t) result
  (** Discovery over shared libraries; never includes memory. *)

  val resolve_content_address : t -> address:string -> (Yojson.Safe.t, Err.t) result
  (** The content ledger: which base/path/anchor/unit an issued address
      names (survives generation drops). *)

  val content_resolve : t -> token:Store_sig.token -> kb:string -> path:string ->
    revision:string option -> (Yojson.Safe.t, Err.t) result
  (** Raw page content from the active generation with its address. *)

  (** {2 Memory} *)

  val memory_sync : t -> ?config:Memory_source.config -> unit -> (Yojson.Safe.t, Err.t) result
  (** One memory sync pass over the registered projects: harness transcripts
      into each project's memory base active generation, discovery over the
      30-day window, BM25 index. *)

  val memory_wake :
    t -> token:Store_sig.token -> project:string option -> cwd:string option ->
    max_lines:int option -> max_bytes:int option ->
    verbatim_lines:int option -> (Yojson.Safe.t, Err.t) result
  (** Session-start recall: a bounded, deterministic cover of one project's
      memory base (newest turns verbatim, older turns as deterministic
      summaries; each addressable by contentRef). *)

  val memory_backlinks : t -> token:Store_sig.token -> kb:string -> path:string ->
    limit:int option -> (Yojson.Safe.t, Err.t) result
  val find_thread : t -> token:Store_sig.token -> thread_id:string ->
    (Yojson.Safe.t, Err.t) result
  val grant_memory : t -> token:Store_sig.token -> principal_id:string ->
    project_id:string -> (Yojson.Safe.t, Err.t) result
  val revoke_memory_grant : t -> token:Store_sig.token -> principal_id:string ->
    project_id:string -> (Yojson.Safe.t, Err.t) result

  (** {2 Jobs and status} *)

  val enqueue_rebuild : t -> token:Store_sig.token -> kb:string ->
    extractor_version:string option -> reason:string option ->
    (Yojson.Safe.t, Err.t) result
  val enqueue_sync : t -> token:Store_sig.token -> kb:string -> force:bool ->
    (Yojson.Safe.t, Err.t) result
  val enqueue_memory_sync_job : t -> token:Store_sig.token ->
    (Yojson.Safe.t, Err.t) result
  val jobs_list : t -> token:Store_sig.token -> limit:int option ->
    status:string option -> (Yojson.Safe.t, Err.t) result
  val status : t -> token:Store_sig.token -> (Yojson.Safe.t, Err.t) result

  val health : t -> (Yojson.Safe.t, Err.t) result

  (** {2 Indexer entry points} *)

  (** Run one job's handler (rebuild | retire | memory-sync | sync). The
      indexer loop owns claim/heartbeat/complete/fail. *)
  val run_job : t -> Store_sig.job ->
    ?checkpoint:(Yojson.Safe.t -> unit) -> unit -> (Jobs.outcome, Err.t) result
end

(** {1 Concrete handles} *)

module Fake : module type of Make (Store_fake)
module Pg : module type of Make (Store_pg)

(** Mint a bearer token and insert it (needs [Admin_tokens]; [Admin] implies
    it). Returns [{token, tokenId, principalId, capabilities}] — the
    plaintext is shown once and never stored. *)
val mint_token :
  'a. (module Store_sig.S with type t = 'a) -> 'a -> token:Store_sig.token ->
  principal_id:string -> capabilities:Store_sig.capability list ->
  project_scope:string list option -> memory_owner:string option ->
  expires_at:float option -> (Yojson.Safe.t, Err.t) result

(** Revoke a token by id (needs [Admin_tokens]). *)
val revoke_token :
  'a. (module Store_sig.S with type t = 'a) -> 'a -> token:Store_sig.token ->
  token_id:string -> (Yojson.Safe.t, Err.t) result

(** An adapter to the HTTP layer's [Api.t] (the transport calls the service
    with a verified [ctx]). *)
module To_api (S : Store_sig.S) : sig
  val of_handle : Make(S).t -> Http.Api.t
end
