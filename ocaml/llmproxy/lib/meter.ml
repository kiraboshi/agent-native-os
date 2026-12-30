(* Quota metering: in-flight counters and rolling token/cost windows rebuilt
   from the ledger. One meter per proxy process, shared by all worker domains.
   State is sharded by principal across [shard_count] mutexes so unrelated
   principals do not contend on one lock; ledger writes go through the
   group-commit writer.

   Rolling windows are kept as fixed-size ring buffers of 1-minute buckets
   (60 for the hourly token limit, 1440 for the daily cost limit), so memory
   per principal is bounded and a quota check is O(1) regardless of how long
   the process has been running or how many requests it has served. *)

type principal_state = {
  mutable hour_tokens : int;      (* tokens in the current hour window *)
  mutable day_cost : float;       (* cost in the current day window *)
  mutable last_minute : int;      (* minute index of the newest bucket *)
  hour_buckets : int array;       (* 60 minutes *)
  day_buckets : float array;      (* 1440 minutes *)
}

let hour_minutes = 60
let day_minutes = 1440

let shard_count = 64

type shard = {
  smutex : Mutex.t;
  mutable inflight : (string * int) list;
  principals : (string, principal_state) Hashtbl.t;
}

type t = {
  store : Store.t;
  writer : Ledger.Writer.t;
  shards : shard array;
  (* SSE subscribers. Each is an [Eio.Stream] of the JSON object for one
     completed request. [Eio.Stream] is thread-safe and cross-domain, which
     matters because charge() runs on whichever worker domain served the
     request while the subscriber is suspended on the domain that accepted
     the /ui/api/events connection. *)
  mutable subscribers : (string, Yojson.Basic.t Eio.Stream.t) Hashtbl.t;
  sub_mutex : Mutex.t;
}

let shard_of (m : t) principal =
  m.shards.(Hashtbl.hash principal land (shard_count - 1))

let empty_state minute =
  { hour_tokens = 0; day_cost = 0.0; last_minute = minute;
    hour_buckets = Array.make hour_minutes 0;
    day_buckets = Array.make day_minutes 0.0 }

(* Advance a principal's buckets to [minute], zeroing any minute that rolled
   out of the hour/day windows and subtracting it from the running totals. *)
let advance (st : principal_state) (minute : int) =
  if minute <> st.last_minute then begin
    let elapsed = minute - st.last_minute in
    if elapsed >= day_minutes then begin
      Array.fill st.hour_buckets 0 hour_minutes 0;
      Array.fill st.day_buckets 0 day_minutes 0.0;
      st.hour_tokens <- 0;
      st.day_cost <- 0.0
    end else begin
      let n = min elapsed day_minutes in
      for i = 1 to n do
        let m = st.last_minute + i in
        let hi = m mod hour_minutes in
        st.hour_tokens <- st.hour_tokens - st.hour_buckets.(hi);
        st.hour_buckets.(hi) <- 0;
        let di = m mod day_minutes in
        st.day_cost <- st.day_cost -. st.day_buckets.(di);
        st.day_buckets.(di) <- 0.0
      done
    end;
    st.last_minute <- minute
  end

let state_in (sh : shard) (principal : string) (minute : int) : principal_state =
  match Hashtbl.find_opt sh.principals principal with
  | Some st -> advance st minute; st
  | None ->
    let st = empty_state minute in
    Hashtbl.replace sh.principals principal st;
    st

(* Evict principal states that have been idle for a full day so the table
   cannot grow without bound when many short-lived principals are seen. *)
let evict_idle (sh : shard) (minute : int) =
  if Hashtbl.length sh.principals > 64 then begin
    let stale = ref [] in
    Hashtbl.iter
      (fun p st -> if minute - st.last_minute >= day_minutes then stale := p :: !stale)
      sh.principals;
    List.iter (Hashtbl.remove sh.principals) !stale
  end

let with_shard (sh : shard) f =
  Mutex.lock sh.smutex;
  Fun.protect ~finally:(fun () -> Mutex.unlock sh.smutex) f

let create store =
  let ledger = Store.ledger store in
  let now = Unix.time () in
  let cutoff = now -. 2.0 *. 86400. in
  let shards =
    Array.init shard_count (fun _ ->
        { smutex = Mutex.create (); inflight = []; principals = Hashtbl.create 8 })
  in
  let t0 = { store; writer = Ledger.Writer.create ledger; shards;
             subscribers = Hashtbl.create 4; sub_mutex = Mutex.create () } in
  (* Rebuild the rolling windows from the last two days of ledger records. *)
  List.iter
    (fun rec_ ->
       if Util.member_s "event" rec_ = Some "usage" then
         match (Util.member_s "principal" rec_, Util.member_f "ts_epoch" rec_) with
         | Some principal, Some ts when ts >= cutoff ->
           let tokens = match Util.member_i "total_tokens" rec_ with Some i -> i | None -> 0 in
           let cost = match Util.member_f "cost_usd" rec_ with Some f -> f | None -> 0.0 in
           let minute = int_of_float (ts /. 60.0) in
           let st = state_in (shard_of t0 principal) principal minute in
           let mi = minute mod hour_minutes in
           st.hour_buckets.(mi) <- st.hour_buckets.(mi) + tokens;
           st.hour_tokens <- st.hour_tokens + tokens;
           let di = minute mod day_minutes in
           st.day_buckets.(di) <- st.day_buckets.(di) +. cost;
           st.day_cost <- st.day_cost +. cost
         | _ -> ())
    (Ledger.records ledger);
  t0

(* ---- live usage events (SSE) ------------------------------------------ *)

(* Register a subscriber. Returns a fresh id and its stream. The stream is
   bounded so a stalled reader cannot grow memory without limit; when full,
   [Eio.Stream.add] blocks the publishing domain, so the publisher uses
   [take_nonblocking] first to drop the oldest event for that subscriber. *)
let subscribe (m : t) : string * Yojson.Basic.t Eio.Stream.t =
  let id = Printf.sprintf "s-%d-%d" (Unix.getpid ()) (Random.bits ()) in
  let q = Eio.Stream.create 256 in
  Mutex.lock m.sub_mutex;
  Fun.protect ~finally:(fun () -> Mutex.unlock m.sub_mutex)
    (fun () -> Hashtbl.replace m.subscribers id q);
  (id, q)

let unsubscribe (m : t) id : unit =
  Mutex.lock m.sub_mutex;
  Fun.protect ~finally:(fun () -> Mutex.unlock m.sub_mutex)
    (fun () -> Hashtbl.remove m.subscribers id)

(* Push one usage event to every subscriber, dropping the oldest queued
   event for a subscriber whose buffer is full. *)
let publish (m : t) (ev : Yojson.Basic.t) : unit =
  Mutex.lock m.sub_mutex;
  let subs = Hashtbl.fold (fun _ q acc -> q :: acc) m.subscribers [] in
  Mutex.unlock m.sub_mutex;
  List.iter
    (fun q ->
       (* A subscriber that has fallen behind keeps the newest events: drop
          the oldest only when the buffer is full, so [add] cannot block the
          request domain. *)
       if Eio.Stream.length q >= 256 then
         ignore (Eio.Stream.take_nonblocking q);
       Eio.Stream.add q ev)
    subs

let inflight_unlocked (sh : shard) p =
  match List.assoc_opt p sh.inflight with Some n -> n | None -> 0

let inflight_of m p =
  let sh = shard_of m p in
  with_shard sh (fun () -> inflight_unlocked sh p)

let enter m p =
  let sh = shard_of m p in
  with_shard sh (fun () ->
      let cur = inflight_unlocked sh p in
      sh.inflight <- (p, cur + 1) :: List.remove_assoc p sh.inflight)

let leave m p =
  let sh = shard_of m p in
  with_shard sh (fun () ->
      let cur = inflight_unlocked sh p in
      let n = max 0 (cur - 1) in
      sh.inflight <- (p, n) :: List.remove_assoc p sh.inflight)

(* Returns a refusal reason code, or None when the request may proceed. *)
let check (m : t) (k : Store.key) : string option =
  let now = Unix.time () in
  let minute = int_of_float (now /. 60.0) in
  match k.expires_at with
  | Some e when now >= e -> Some "key_expired"
  | _ ->
    let sh = shard_of m k.principal in
    with_shard sh (fun () ->
        evict_idle sh minute;
        match k.max_concurrent_requests with
        | Some n when inflight_unlocked sh k.principal >= n -> Some "max_concurrent_requests"
        | _ ->
          let st = state_in sh k.principal minute in
          (match k.max_tokens_per_hour with
           | Some limit when st.hour_tokens >= limit -> Some "max_tokens_per_hour"
           | _ ->
             (match k.max_cost_per_day with
              | Some limit when st.day_cost >= limit -> Some "max_cost_per_day"
              | _ -> None)))

(* Record one completed request. [usage] is the provider's usage object, or
   None when the provider reported none (logged with zero tokens so the
   request remains auditable). *)
let charge (m : t) ~(key : Store.key) ~provider ~model ~(usage : Yojson.Basic.t option)
    ~(price : Pricing.price option) ~request_id ~status ~streamed ~disconnected
    ?duration_ms ?session_id ?agent_id () : unit =
  let open Util in
  let usage = match usage with Some u -> u | None -> `Assoc [] in
  let usage_present = usage <> `Assoc [] in
  let prompt = match member_i "prompt_tokens" usage with Some i -> i | None -> 0 in
  let completion = match member_i "completion_tokens" usage with Some i -> i | None -> 0 in
  let cached =
    match member "prompt_tokens_details" usage with
    | Some d -> (match member_i "cached_tokens" d with Some c -> c | None -> 0)
    | None ->
      (match member_i "prompt_cache_hit_tokens" usage with
       | Some c -> c
       | None -> (match member_i "cached_tokens" usage with Some c -> c | None -> 0))
  in
  let total = match member_i "total_tokens" usage with Some t -> t | None -> prompt + completion in
  let reported = member_f "cost" usage in
  (* Our own split of the cost: cached prefix (cached input tokens at the
     cached-input price) vs. new inference (uncached input + completion). *)
  let p_in, p_out, p_cache =
    match price with
    | Some p -> (p.Pricing.input, p.Pricing.output, p.Pricing.cached_input)
    | None -> (0.0, 0.0, 0.0)
  in
  let uncached = max 0 (prompt - cached) in
  let cached_cost = float_of_int cached *. p_cache in
  let uncached_cost = float_of_int uncached *. p_in in
  let completion_cost = float_of_int completion *. p_out in
  let table_cost = cached_cost +. uncached_cost +. completion_cost in
  let new_inference_cost = uncached_cost +. completion_cost in
  let cost =
    match reported with
    | Some c -> c
    | None -> (match price with Some _ -> table_cost | None -> 0.0)
  in
  let cost_source =
    match reported, price with
    | Some _, _ -> "reported"
    | None, Some _ -> "table"
    | None, None -> "none"
  in
  let now = Unix.time () in
  let fields =
    [ ("principal", `String key.principal);
      ("provider", `String provider);
      ("model", `String model);
      ("key_id", `String key.id);
      ("request_id", `String request_id);
      ("status", `Int status);
      ("streamed", `Bool streamed);
      ("disconnected", `Bool disconnected);
      ("prompt_tokens", `Int prompt);
      ("completion_tokens", `Int completion);
      ("cached_tokens", `Int cached);
      ("uncached_input_tokens", `Int uncached);
      ("total_tokens", `Int total);
      ("cost_usd", `Float cost);
      ("cached_input_cost_usd", `Float cached_cost);
      ("new_inference_cost_usd", `Float new_inference_cost);
      ("uncached_input_cost_usd", `Float uncached_cost);
      ("completion_cost_usd", `Float completion_cost);
      ("computed_cost_usd", `Float table_cost);
      ("priced", `Bool (price <> None || reported <> None));
      ("cost_source", `String cost_source);
      ("duration_ms", (match duration_ms with Some d -> `Float d | None -> `Null));
      ("session_id", (match session_id with Some v -> `String v | None -> `Null));
      ("agent_id", (match agent_id with Some v -> `String v | None -> `Null));
      ("ts_epoch", `Float now) ]
    @ (if usage_present then [] else [("usage_missing", `Bool true)])
  in
  Ledger.Writer.append_async m.writer "usage" fields;
  (* Push the same record to SSE subscribers. Reuse the ledger fields so the
     stream and the ledger cannot drift apart. *)
  publish m (`Assoc fields);
  let sh = shard_of m key.principal in
  with_shard sh (fun () ->
      let minute = int_of_float (now /. 60.0) in
      evict_idle sh minute;
      let st = state_in sh key.principal minute in
      let mi = minute mod hour_minutes in
      st.hour_buckets.(mi) <- st.hour_buckets.(mi) + total;
      st.hour_tokens <- st.hour_tokens + total;
      let di = minute mod day_minutes in
      st.day_buckets.(di) <- st.day_buckets.(di) +. cost;
      st.day_cost <- st.day_cost +. cost)

let log m event fields =
  ignore (Ledger.Writer.append m.writer event fields)

let deny m ~principal ~provider ~reason ~path =
  ignore
    (Ledger.Writer.append m.writer "denied"
       [ ("principal", `String principal);
         ("provider", `String provider);
         ("reason", `String reason);
         ("path", `String path) ])
