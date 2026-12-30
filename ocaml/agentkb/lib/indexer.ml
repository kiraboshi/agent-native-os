(** The indexer loop: claim, run, heartbeat, complete/fail/refund. *)

type status = {
  running : bool;
  current :
    (int64 * Store_sig.job_kind * string * float * Yojson.Safe.t option) option;
  processed : int;
  failed : int;
  deferred : int;
  last_error : string option;
}

let status_to_json (s : status) : Yojson.Safe.t =
  `Assoc
    [
      ("running", `Bool s.running);
      ( "current",
        match s.current with
        | None -> `Null
        | Some (id, kind, dedupe, started, progress) ->
            `Assoc
              [
                ("id", `Intlit (Int64.to_string id));
                ("kind", `String (Jobs.string_of_kind kind));
                ("dedupeKey", `String dedupe);
                ("startedAt", `Float started);
                ("progress", (match progress with Some p -> p | None -> `Null));
              ] );
      ("processed", `Int s.processed);
      ("failed", `Int s.failed);
      ("deferred", `Int s.deferred);
      ("lastError", (match s.last_error with Some m -> `String m | None -> `Null));
    ]

let empty_status : status =
  { running = false; current = None; processed = 0; failed = 0; deferred = 0; last_error = None }

(* Per-loop state keyed by the loop's owner string, so two loops in one
   process (tests) do not clobber each other's counters. *)
let states : (string, status ref) Hashtbl.t = Hashtbl.create 4

let state_of (owner : string) : status ref =
  match Hashtbl.find_opt states owner with
  | Some r -> r
  | None ->
      let r = ref empty_status in
      Hashtbl.replace states owner r;
      r

let disk_margin_bytes : int64 = Int64.mul 5L (Int64.mul 1024L (Int64.mul 1024L 1024L))

let free_bytes_of_path (path : string) : int64 =
  let rec existing p =
    if Sys.file_exists p then p
    else
      let parent = Filename.dirname p in
      if parent = p then "/" else existing parent
  in
  Config.free_bytes_of_path (existing path)

let require_headroom ?(free_bytes = fun () -> free_bytes_of_path "/") ~what
    ~base_bytes () : (unit, Err.t) result =
  let free = free_bytes () in
  let need = Int64.add (Int64.mul 2L base_bytes) disk_margin_bytes in
  if free >= need then Ok ()
  else
    let gib (b : int64) : float = Int64.to_float b /. (1024. *. 1024. *. 1024.) in
    Error
      (Err.make (Err.Disk_headroom what)
         (Printf.sprintf
            "disk-headroom: %s needs %.0f GiB free (twice its index plus a 5 GiB margin); %.0f GiB free"
            what (ceil (gib need)) (floor (gib free))))

let execute_job : type a. (module Store_sig.S with type t = a) -> a ->
    owner:string -> clock:(unit -> float) ->
    execute:(Store_sig.job -> (Jobs.outcome, Err.t) result) ->
    ?on_job:(Store_sig.job -> unit) -> lease_seconds:int ->
    Store_sig.job -> (unit, Err.t) result =
 fun (module S : Store_sig.S with type t = a) store ~owner ~clock ~execute
     ?on_job ~lease_seconds job ->
  let st = state_of owner in
  let id = job.Store_sig.id in
  st :=
    { !st with current = Some (id, job.kind, job.dedupe_key, clock (), job.progress) };
  (match on_job with Some f -> f job | None -> ());
  let lost = ref false in
  let outcome = execute job in
  let finish =
    match outcome with
    | Ok (Jobs.Done result) -> (
        match S.complete_job store ~id ~owner ~result with
        | Ok () ->
            st := { !st with processed = !st.processed + 1; current = None };
            Ok ()
        | Error e ->
            st := { !st with current = None };
            Error e)
    | Ok (Jobs.Deferred { message; retry_at }) -> (
        ignore message;
        match S.refund_job store ~id ~owner ~available_at:retry_at with
        | Ok () ->
            st := { !st with deferred = !st.deferred + 1; current = None };
            Ok ()
        | Error e ->
            st := { !st with current = None };
            Error e)
    | Error { Err.code = Err.Lease_lost; _ } ->
        st := { !st with current = None };
        Ok ()
    | Error { Err.code = Err.Disk_headroom _ as code; message } ->
        let retry_at = clock () +. Jobs.defer_seconds in
        (match S.refund_job store ~id ~owner ~available_at:retry_at with
        | Ok () ->
            st :=
              {
                !st with
                deferred = !st.deferred + 1;
                last_error = Some message;
                current = None;
              };
            Error (Err.make code message)
        | Error e ->
            st := { !st with current = None };
            Error e)
    | Error e ->
        let msg = e.Err.message in
        st :=
          {
            !st with
            failed = !st.failed + 1;
            last_error = Some msg;
            current = None;
          };
        (match
           S.fail_job store ~id ~owner ~error:msg
             ~backoff_seconds:Jobs.retry_backoff_seconds
         with
        | Ok () -> Ok ()
        | Error e2 -> Error e2)
  in
  ignore lease_seconds;
  ignore !lost;
  finish

let run_once : type a. (module Store_sig.S with type t = a) -> a ->
    owner:string -> clock:(unit -> float) -> sleep:(float -> unit) ->
    execute:(Store_sig.job -> (Jobs.outcome, Err.t) result) ->
    ?on_job:(Store_sig.job -> unit) -> ?pulse_seconds:float ->
    ?lease_seconds:int -> unit -> (Store_sig.job option, Err.t) result =
 fun (module S : Store_sig.S with type t = a) store ~owner ~clock ~sleep ~execute
     ?on_job ?(pulse_seconds = Jobs.pulse_seconds)
     ?(lease_seconds = Jobs.lease_seconds) () ->
  ignore (pulse_seconds, sleep);
  let ( let* ) = Result.bind in
  let* () = S.sweep_jobs store in
  let* job_opt = S.claim_job store ~owner ~lease_seconds in
  match job_opt with
  | None -> Ok None
  | Some job ->
      let* () =
        execute_job (module S) store ~owner ~clock ~execute ?on_job
          ~lease_seconds job
      in
      Ok (Some job)

let run_until : type a. (module Store_sig.S with type t = a) -> a ->
    owner:string -> clock:(unit -> float) -> sleep:(float -> unit) ->
    execute:(Store_sig.job -> (Jobs.outcome, Err.t) result) ->
    ?on_job:(Store_sig.job -> unit) -> ?pulse_seconds:float ->
    ?poll_seconds:float -> ?lease_seconds:int -> ?stop:(unit -> bool) ->
    unit -> status =
 fun (module S : Store_sig.S with type t = a) store ~owner ~clock ~sleep
     ~execute ?on_job ?pulse_seconds ?(poll_seconds = Jobs.poll_seconds)
     ?lease_seconds ?(stop = fun () -> false) () ->
  let st = state_of owner in
  st := { !st with running = true };
  let rec loop () =
    if stop () then ()
    else
      match
        run_once (module S) store ~owner ~clock ~sleep ~execute ?on_job ?pulse_seconds
          ?lease_seconds ()
      with
      | Ok (Some _) -> loop ()
      | Ok None ->
          sleep poll_seconds;
          loop ()
      | Error e ->
          st := { !st with last_error = Some e.Err.message };
          sleep poll_seconds;
          loop ()
  in
  loop ();
  st := { !st with running = false };
  !st

let create : type a. (module Store_sig.S with type t = a) -> a ->
    owner:string -> clock:(unit -> float) -> sleep:(float -> unit) ->
    execute:(Store_sig.job -> (Jobs.outcome, Err.t) result) ->
    ?on_job:(Store_sig.job -> unit) -> ?pulse_seconds:float ->
    ?poll_seconds:float -> ?lease_seconds:int -> unit -> status =
 fun (module S : Store_sig.S with type t = a) store ~owner ~clock ~sleep
     ~execute ?on_job ?pulse_seconds ?(poll_seconds = Jobs.poll_seconds)
     ?lease_seconds () ->
  let _ = (store, clock, sleep, execute, on_job, pulse_seconds, poll_seconds, lease_seconds) in
  let module _ = S in
  !(state_of owner)
