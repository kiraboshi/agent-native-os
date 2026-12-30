(** The indexer loop (spec §2.1.4, K38–K40): claim a leased job, run its
    handler with a heartbeat pulse, complete/fail/refund. One job at a time
    per indexer; the store's lease table makes two indexers safe.

    The loop is written against injected [clock] and [sleep] functions so
    tests run it deterministically (claim one job and execute it, or run
    until the queue is empty with a fake clock). *)

type status = {
  running : bool;
  current :
    (int64 * Store_sig.job_kind * string * float * Yojson.Safe.t option) option;
      (** id, kind, dedupe key, started at, last progress *)
  processed : int;
  failed : int;
  deferred : int;
  last_error : string option;
}

val status_to_json : status -> Yojson.Safe.t

(** [create ~store ~owner ~clock ~sleep ~execute ~?on_job ?pulse_seconds
    ?poll_seconds ()]: a loop. [execute job] runs the job's handler (the
    service's [run_job]); [sleep seconds] yields for a while (wakeable by
    [kick]). *)
val create :
  'a. (module Store_sig.S with type t = 'a) -> 'a -> owner:string ->
  clock:(unit -> float) ->
  sleep:(float -> unit) ->
  execute:(Store_sig.job -> (Jobs.outcome, Err.t) result) ->
  ?on_job:(Store_sig.job -> unit) ->
  ?pulse_seconds:float -> ?poll_seconds:float -> ?lease_seconds:int ->
  unit -> status

(** One iteration: sweep expired leases, claim the next runnable job and run
    it. Returns the job run, or [None] when nothing is runnable. *)
val run_once :
  'a. (module Store_sig.S with type t = 'a) -> 'a -> owner:string ->
  clock:(unit -> float) ->
  sleep:(float -> unit) ->
  execute:(Store_sig.job -> (Jobs.outcome, Err.t) result) ->
  ?on_job:(Store_sig.job -> unit) -> ?pulse_seconds:float ->
  ?lease_seconds:int -> unit -> (Store_sig.job option, Err.t) result

(** The loop body: run [run_once] until [stop] is true; sleep the poll
    interval when idle. *)
val run_until :
  'a. (module Store_sig.S with type t = 'a) -> 'a -> owner:string ->
  clock:(unit -> float) ->
  sleep:(float -> unit) ->
  execute:(Store_sig.job -> (Jobs.outcome, Err.t) result) ->
  ?on_job:(Store_sig.job -> unit) -> ?pulse_seconds:float ->
  ?poll_seconds:float -> ?lease_seconds:int -> ?stop:(unit -> bool) ->
  unit -> status

(** Disk headroom (K40): [free_bytes] on the volume holding the database
    must be at least [2 × base_bytes + 5 GiB]. [Err.Disk_headroom] otherwise. *)
val require_headroom :
  ?free_bytes:(unit -> int64) -> what:string -> base_bytes:int64 ->
  unit -> (unit, Err.t) result

(** Free bytes on the filesystem holding [path] ([Unix.statfs]). *)
val free_bytes_of_path : string -> int64
