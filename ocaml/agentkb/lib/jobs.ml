(** Leased job helpers: enqueue wrappers with dedupe keys and the job JSON. *)

let lease_seconds = 120
let retry_backoff_seconds = 60
let poll_seconds = 15.
let pulse_seconds = 30.
let defer_seconds = 15. *. 60.

let dedupe_rebuild ~base () = "rebuild:" ^ base ^ ":" ^ Version.service_version
let dedupe_memory_sync () = "memory-sync"
let dedupe_sync ~base () = "sync:" ^ base
let dedupe_retire ~base () = "retire:" ^ base

let enqueue_rebuild : type a. (module Store_sig.S with type t = a) -> a ->
    base_id:string -> base_name:string -> ?extractor_version:string ->
    ?reason:string -> unit -> (Store_sig.job, Err.t) result =
 fun (module S : Store_sig.S with type t = a) store ~base_id ~base_name
     ?extractor_version ?reason () ->
  let payload =
    `Assoc
      [
        ("base", `String base_name);
        ( "extractorVersion",
          match extractor_version with
          | Some v -> `String v
          | None -> `Null );
        ("reason", `String (Option.value reason ~default:"rebuild"));
      ]
  in
  S.enqueue_job store ~kind:Store_sig.Rebuild ~base_id
    ~dedupe_key:(dedupe_rebuild ~base:base_name ()) ~payload ~priority:0
    ~max_attempts:3

let enqueue_sync : type a. (module Store_sig.S with type t = a) -> a ->
    base_id:string -> base_name:string -> ?force:bool ->
    unit -> (Store_sig.job, Err.t) result =
 fun (module S : Store_sig.S with type t = a) store ~base_id ~base_name ?force () ->
  let payload =
    `Assoc
      [
        ("base", `String base_name);
        ("force", `Bool (Option.value force ~default:false));
      ]
  in
  S.enqueue_job store ~kind:Store_sig.Sync ~base_id
    ~dedupe_key:(dedupe_sync ~base:base_name ()) ~payload ~priority:0
    ~max_attempts:3

let enqueue_memory_sync : type a. (module Store_sig.S with type t = a) -> a ->
    ?priority:int -> payload:Yojson.Safe.t -> unit -> (Store_sig.job, Err.t) result =
 fun (module S : Store_sig.S with type t = a) store ?priority ~payload () ->
  S.enqueue_job store ~kind:Store_sig.Memory_sync ~base_id:""
    ~dedupe_key:(dedupe_memory_sync ()) ~payload
    ~priority:(Option.value priority ~default:(-1))
    ~max_attempts:3

let enqueue_retire : type a. (module Store_sig.S with type t = a) -> a ->
    base_id:string -> base_name:string -> (Store_sig.job, Err.t) result =
 fun (module S : Store_sig.S with type t = a) store ~base_id ~base_name ->
  S.enqueue_job store ~kind:Store_sig.Retire ~base_id
    ~dedupe_key:(dedupe_retire ~base:base_name ())
    ~payload:(`Assoc [ ("name", `String base_name) ]) ~priority:0
    ~max_attempts:3

type outcome =
  | Done of Yojson.Safe.t
  | Deferred of { message : string; retry_at : float }

let string_of_kind = function
  | Store_sig.Rebuild -> "rebuild"
  | Retire -> "retire"
  | Memory_sync -> "memory-sync"
  | Sync -> "sync"

let kind_of_string = function
  | "rebuild" -> Some Store_sig.Rebuild
  | "retire" -> Some Store_sig.Retire
  | "memory-sync" -> Some Store_sig.Memory_sync
  | "sync" -> Some Store_sig.Sync
  | _ -> None

let string_of_status = function
  | Store_sig.Queued -> "queued"
  | Running -> "running"
  | Succeeded -> "succeeded"
  | Failed -> "failed"

let opt_float = function Some f -> `Float f | None -> `Null
let opt_string = function Some s -> `String s | None -> `Null

let job_to_json (j : Store_sig.job) : Yojson.Safe.t =
  `Assoc
    [
      ("id", `Intlit (Int64.to_string j.id));
      ("kind", `String (string_of_kind j.kind));
      ("baseId", `String j.base_id);
      ("status", `String (string_of_status j.status));
      ("priority", `Int j.priority);
      ("dedupeKey", `String j.dedupe_key);
      ("payload", j.payload);
      ("progress", (match j.progress with Some p -> p | None -> `Null));
      ("result", (match j.result with Some r -> r | None -> `Null));
      ("attempts", `Int j.attempts);
      ("maxAttempts", `Int j.max_attempts);
      ("leaseOwner", opt_string j.lease_owner);
      ("leaseExpiresAt", opt_float j.lease_expires_at);
      ("availableAt", `Float j.available_at);
      ("createdAt", `Float j.created_at);
    ]
