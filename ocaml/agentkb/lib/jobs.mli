(** Leased job helpers (spec §2.1.4, K38). Thin wrappers over [Store_sig.S]
    with the enqueue dedupe keys the service uses, plus the handler-facing
    outcome type.

    - [rebuild] jobs dedupe on [rebuild:<base>:<service_version>].
    - [memory-sync] jobs dedupe on [memory-sync].
    - [sync] jobs dedupe on [sync:<base>].
    - [retire] jobs dedupe on [retire:<base>].

    A deferral (for example [Err.Disk_headroom]) is not a failed attempt: the
    loop refunds the attempt and re-queues the job for later. *)

val lease_seconds : int
val retry_backoff_seconds : int
val poll_seconds : float
val pulse_seconds : float
val defer_seconds : float

val dedupe_rebuild : base:string -> unit -> string
val dedupe_memory_sync : unit -> string
val dedupe_sync : base:string -> unit -> string
val dedupe_retire : base:string -> unit -> string

(** Enqueue wrappers (store dedupe returns the open job when one exists). *)
val enqueue_rebuild :
  'a. (module Store_sig.S with type t = 'a) -> 'a -> base_id:string ->
  base_name:string -> ?extractor_version:string -> ?reason:string ->
  unit -> (Store_sig.job, Err.t) result

val enqueue_sync :
  'a. (module Store_sig.S with type t = 'a) -> 'a -> base_id:string ->
  base_name:string -> ?force:bool -> unit -> (Store_sig.job, Err.t) result

val enqueue_memory_sync :
  'a. (module Store_sig.S with type t = 'a) -> 'a -> ?priority:int ->
  payload:Yojson.Safe.t -> unit -> (Store_sig.job, Err.t) result

val enqueue_retire :
  'a. (module Store_sig.S with type t = 'a) -> 'a -> base_id:string ->
  base_name:string -> (Store_sig.job, Err.t) result

(** The outcome of one handler run. *)
type outcome =
  | Done of Yojson.Safe.t
  | Deferred of { message : string; retry_at : float }

val string_of_kind : Store_sig.job_kind -> string
val kind_of_string : string -> Store_sig.job_kind option
val string_of_status : Store_sig.job_status -> string

(** Job record to JSON (the [agentkb_jobs] shape). *)
val job_to_json : Store_sig.job -> Yojson.Safe.t
