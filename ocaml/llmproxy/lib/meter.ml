(* Quota metering: in-flight counters and rolling token/cost windows rebuilt
   from the ledger. One meter per proxy process, shared by all worker domains;
   the in-memory state is guarded by [mutex] and ledger writes go through the
   group-commit writer. *)

type event = {
  principal : string;
  ts_epoch : float;
  total_tokens : int;
  cost_usd : float;
}

type t = {
  store : Store.t;
  writer : Ledger.Writer.t;
  mutex : Mutex.t;
  mutable inflight : (string * int) list;
  mutable events : event list;
}

let create store =
  let ledger = Store.ledger store in
  let cutoff = Unix.time () -. 2.0 *. 86400. in
  let events =
    List.filter_map
      (fun rec_ ->
        if Util.member_s "event" rec_ <> Some "usage" then None
        else
          match (Util.member_s "principal" rec_, Util.member_f "ts_epoch" rec_) with
          | Some principal, Some ts when ts >= cutoff ->
            Some
              { principal; ts_epoch = ts;
                total_tokens = (match Util.member_i "total_tokens" rec_ with Some i -> i | None -> 0);
                cost_usd = (match Util.member_f "cost_usd" rec_ with Some f -> f | None -> 0.0) }
          | _ -> None)
      (Ledger.records ledger)
  in
  { store; writer = Ledger.Writer.create ledger; mutex = Mutex.create ();
    inflight = []; events }

let with_mutex m f =
  Mutex.lock m.mutex;
  Fun.protect ~finally:(fun () -> Mutex.unlock m.mutex) f

let inflight_unlocked m p =
  match List.assoc_opt p m.inflight with Some n -> n | None -> 0

let inflight_of m p =
  with_mutex m (fun () -> inflight_unlocked m p)

let enter m p =
  with_mutex m (fun () ->
      let cur = match List.assoc_opt p m.inflight with Some n -> n | None -> 0 in
      m.inflight <- (p, cur + 1) :: List.remove_assoc p m.inflight)

let leave m p =
  with_mutex m (fun () ->
      let cur = match List.assoc_opt p m.inflight with Some n -> n | None -> 0 in
      let n = max 0 (cur - 1) in
      m.inflight <- (p, n) :: List.remove_assoc p m.inflight)

let window_unlocked m ~principal ~seconds =
  let since = Unix.time () -. seconds in
  List.filter (fun e -> e.principal = principal && e.ts_epoch >= since) m.events

let window m ~principal ~seconds =
  with_mutex m (fun () -> window_unlocked m ~principal ~seconds)

(* Returns a refusal reason code, or None when the request may proceed. *)
let check (m : t) (k : Store.key) : string option =
  with_mutex m @@ fun () ->
  let now = Unix.time () in
  match k.expires_at with
  | Some e when now >= e -> Some "key_expired"
  | _ ->
    (match k.max_concurrent_requests with
     | Some n when inflight_unlocked m k.principal >= n -> Some "max_concurrent_requests"
     | _ ->
       (match k.max_tokens_per_hour with
        | Some limit ->
          let used = List.fold_left (fun a e -> a + e.total_tokens) 0 (window_unlocked m ~principal:k.principal ~seconds:3600.) in
          if used >= limit then Some "max_tokens_per_hour" else
            (match k.max_cost_per_day with
             | Some limit ->
               let used = List.fold_left (fun a e -> a +. e.cost_usd) 0. (window_unlocked m ~principal:k.principal ~seconds:86400.) in
               if used >= limit then Some "max_cost_per_day" else None
             | None -> None)
        | None ->
          (match k.max_cost_per_day with
           | Some limit ->
             let used = List.fold_left (fun a e -> a +. e.cost_usd) 0. (window_unlocked m ~principal:k.principal ~seconds:86400.) in
             if used >= limit then Some "max_cost_per_day" else None
           | None -> None)))

(* Record one completed request. [usage] is the provider's usage object, or
   None when the provider reported none (logged with zero tokens so the
   request remains auditable). *)
let charge (m : t) ~(key : Store.key) ~provider ~model ~(usage : Yojson.Basic.t option)
    ~(price : Pricing.price option) ~request_id ~status ~streamed ~disconnected
    : unit =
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
      ("ts_epoch", `Float now) ]
    @ (if usage_present then [] else [("usage_missing", `Bool true)])
  in
  Ledger.Writer.append_async m.writer "usage" fields;
  with_mutex m (fun () ->
      m.events <- { principal = key.principal; ts_epoch = now; total_tokens = total; cost_usd = cost } :: m.events)

let log m event fields =
  ignore (Ledger.Writer.append m.writer event fields)

let deny m ~principal ~provider ~reason ~path =
  ignore
    (Ledger.Writer.append m.writer "denied"
       [ ("principal", `String principal);
         ("provider", `String provider);
         ("reason", `String reason);
         ("path", `String path) ])
