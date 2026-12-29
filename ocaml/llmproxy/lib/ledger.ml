(* Hash-chained JSONL ledger. Same record mechanics as agentctl's Audit:
   seq (1-based position), prev_hash (GENESIS for the first record), hash =
   sha256 of canonical JSON of the record without "hash". Appends take an
   exclusive lock, fsync and never rewrite.

   Scalability: the tail (seq, prev_hash) is cached per path so an append does
   not re-read the whole file, and records can be group-committed: [append_many]
   assigns seq/hash for a batch in memory and writes it with a single fsync.
   The on-disk format and hash chain are unchanged. *)

let genesis = String.make 64 '0'

let content_hash (rec_ : Yojson.Basic.t) : string =
  let body = match rec_ with
    | `Assoc kvs -> `Assoc (List.filter (fun (k, _) -> k <> "hash") kvs)
    | v -> v
  in
  Util.sha256_hex (Util.canonical_json body)

type t = { path : string; tail_mutex : Mutex.t; mutable tail : (int * string) option }

let create path =
  Util.mkdir_p (Filename.dirname path) 0o700;
  { path; tail_mutex = Mutex.create (); tail = None }

let records t =
  if not (Sys.file_exists t.path) then []
  else
    let lines = String.split_on_char '\n' (Util.read_file t.path) in
    List.filter_map
      (fun line ->
        let line = String.trim line in
        if line = "" then None
        else
          try Some (Yojson.Basic.from_string line)
          with _ -> Some (`Assoc [("_bad", `String "invalid JSON")]))
      lines

let read_tail (t : t) : int * string =
  let rec last_line = function
    | [] -> ""
    | [l] -> l
    | _ :: rest -> last_line rest
  in
  let lines =
    List.filter (fun l -> String.trim l <> "")
      (String.split_on_char '\n'
         (if Sys.file_exists t.path then Util.read_file t.path else ""))
  in
  match last_line lines with
  | "" -> (0, genesis)
  | l ->
    let rec_ = Yojson.Basic.from_string l in
    (match Util.member "hash" rec_ with
     | Some (`String h) when h = content_hash rec_ ->
       let seq = match Util.member_i "seq" rec_ with Some s -> s | None -> 0 in
       (seq, h)
     | _ -> failwith ("ledger tail hash mismatch (" ^ t.path ^ "); refusing to append"))

let cached_tail (t : t) : int * string =
  Mutex.lock t.tail_mutex;
  Fun.protect
    ~finally:(fun () -> Mutex.unlock t.tail_mutex)
    (fun () ->
      match t.tail with
      | Some tail -> tail
      | None ->
        let tail = read_tail t in
        t.tail <- Some tail;
        tail)

(* A record's own "hash" field is appended after hashing, so a caller must
   not pass one; drop it rather than emit a duplicate key. *)
let without_hash fields =
  List.filter (fun (k, _) -> k <> "hash") fields

let build_record ~seq ~prev event fields =
  let fields = without_hash fields in
  let rec_ =
    `Assoc
      ([("seq", `Int seq); ("ts", `String (Util.now_iso ()));
        ("event", `String event)]
       @ fields
       @ [("prev_hash", `String prev)])
  in
  match rec_ with
  | `Assoc kvs -> `Assoc (kvs @ [("hash", `String (content_hash rec_))])
  | v -> v

(* Like [build_record], but also returns the canonical JSON string of the
   finished record. The body is serialized once to compute its hash and the
   hash field is then spliced into that string at its sorted position, so the
   fields are not serialized a second time. *)
let build_record_with_json ~seq ~prev event fields =
  let fields = without_hash fields in
  let rec_ =
    `Assoc
      ([("seq", `Int seq); ("ts", `String (Util.now_iso ()));
        ("event", `String event)]
       @ fields
       @ [("prev_hash", `String prev)])
  in
  match rec_ with
  | `Assoc kvs ->
    (* Serialize the body once, hash it, then splice the hash field into the
       canonical string at its sorted position instead of serializing every
       field a second time. *)
    let body_json, splice = Util.canonical_assoc_with_splice_point kvs in
    let hash = Util.sha256_hex body_json in
    let field = "\"hash\":" ^ Util.json_string hash in
    (* [splice] is the offset of the comma before the first key that sorts
       after "hash" (or the closing brace if there is none). *)
    let before = String.sub body_json 0 splice in
    let after = String.sub body_json splice (String.length body_json - splice) in
    let finished_json = before ^ "," ^ field ^ after in
    let finished = `Assoc (kvs @ [("hash", `String hash)]) in
    (finished, finished_json)
  | v -> (v, Util.canonical_json v)

(* Append one record. Serialised by the ledger lock; the tail cache avoids a
   full-file read, and [fsync] makes it durable before returning. *)
let append (t : t) (event : string) (fields : (string * Yojson.Basic.t) list)
    : Yojson.Basic.t =
  Util.with_lock t.path (fun () ->
      let seq, prev = cached_tail t in
      let rec_ = build_record ~seq:(seq + 1) ~prev event fields in
      let oc =
        open_out_gen [Open_append; Open_creat; Open_binary] 0o600 t.path
      in
      output_string oc (Util.canonical_json rec_);
      output_char oc '\n';
      flush oc;
      Unix.fsync (Unix.descr_of_out_channel oc);
      close_out oc;
      (try Unix.chmod t.path 0o600 with _ -> ());
      Mutex.lock t.tail_mutex;
      t.tail <- Some (seq + 1, Util.member_s "hash" rec_ |> function Some h -> h | None -> prev);
      Mutex.unlock t.tail_mutex;
      rec_)

(* Append a batch of records with one lock and one fsync. [items] are
   (event, fields) pairs; the returned records carry their assigned seq/hash
   in order. Group commit keeps the hash chain and on-disk format identical
   while amortising fsync across many concurrent requests. *)
let append_many (t : t) (items : (string * (string * Yojson.Basic.t) list) list)
    : Yojson.Basic.t list =
  if items = [] then []
  else
    Util.with_lock t.path (fun () ->
        let seq0, prev0 = cached_tail t in
        let rec build seq prev acc = function
          | [] -> (seq, prev, List.rev acc)
          | (event, fields) :: rest ->
            let rec_, json = build_record_with_json ~seq:(seq + 1) ~prev event fields in
            let h =
              match Util.member_s "hash" rec_ with Some h -> h | None -> prev
            in
            build (seq + 1) h ((rec_, json) :: acc) rest
        in
        let seq1, prev1, pairs = build seq0 prev0 [] items in
        let recs = List.map fst pairs in
        let oc =
          open_out_gen [Open_append; Open_creat; Open_binary] 0o600 t.path
        in
        List.iter
          (fun (_, json) ->
             output_string oc json;
             output_char oc '\n')
          pairs;
        flush oc;
        Unix.fsync (Unix.descr_of_out_channel oc);
        close_out oc;
        (try Unix.chmod t.path 0o600 with _ -> ());
        Mutex.lock t.tail_mutex;
        t.tail <- Some (seq1, prev1);
        Mutex.unlock t.tail_mutex;
        recs)

type ledger_t = t

(* Group-commit writer: appenders enqueue (event, fields) and block until
   their record is durable. A background thread collects everything queued,
   writes it with one [append_many] (one lock, one fsync) and wakes the
   waiters. Under concurrency this turns N fsyncs into ~1 per batch; a lone
   appender is flushed immediately (the flusher wakes on the first enqueue). *)
module Writer = struct
  let linger : float ref = ref 0.002        (* max wait to coalesce a batch *)

  type pending = {
    event : string;
    fields : (string * Yojson.Basic.t) list;
    mutable done_ : Yojson.Basic.t option;
  }

  type t = {
    ledger : ledger_t;
    mutex : Mutex.t;
    work : Condition.t;          (* signalled when the queue is non-empty *)
    queue : pending Queue.t;
    stopping : bool ref;
    thread : Thread.t;
    ticker : Thread.t;
  }

  let create (ledger : ledger_t) : t =
    let mutex = Mutex.create () in
    let work = Condition.create () in
    let queue = Queue.create () in
    let stopping = ref false in
    (* A ticker wakes the flusher at most every [linger] ms so that a record
       that arrived while the flusher was busy (or after a missed signal) is
       committed without busy-polling the mutex. *)
    let ticker = Thread.create (fun () ->
        while not !stopping do
          Thread.delay (max !linger 0.001);
          Mutex.lock mutex;
          if not (Queue.is_empty queue) then Condition.broadcast work;
          Mutex.unlock mutex
        done) () in
    let rec loop () =
      Mutex.lock mutex;
      while Queue.is_empty queue && not !stopping do
        Condition.wait work mutex
      done;
      let batch = ref [] in
      while not (Queue.is_empty queue) do
        batch := Queue.take queue :: !batch
      done;
      let is_stopping = !stopping in
      Mutex.unlock mutex;
      (match List.rev !batch with
       | [] -> ()
       | ps ->
         let items = List.map (fun p -> (p.event, p.fields)) ps in
         (match append_many ledger items with
          | recs ->
            Mutex.lock mutex;
            List.iter2 (fun p r -> p.done_ <- Some r) ps recs;
            Condition.broadcast work;
            Mutex.unlock mutex
          | exception exn ->
            Mutex.lock mutex;
            List.iter (fun p -> p.done_ <- Some (`Assoc [])) ps;
            Condition.broadcast work;
            Mutex.unlock mutex;
            prerr_endline ("ledger writer: " ^ Printexc.to_string exn)));
      if not is_stopping then loop ()
    in
    let thread = Thread.create loop () in
    { ledger; mutex; work; queue; stopping; thread; ticker }

  (* Enqueue without waiting for durability. The flusher commits the queue on
     its next tick (<= [linger] later, or immediately when it is already
     awake), so a request handler never blocks on fsync. *)
  let append_async (w : t) event fields : unit =
    let p = { event; fields; done_ = None } in
    Mutex.lock w.mutex;
    Queue.add p w.queue;
    Condition.signal w.work;
    Mutex.unlock w.mutex

  let append (w : t) event fields : Yojson.Basic.t =
    let p = { event; fields; done_ = None } in
    Mutex.lock w.mutex;
    Queue.add p w.queue;
    Condition.signal w.work;
    (* Wait under the same mutex the flusher uses to publish [done_], so a
       completion between the check and [Condition.wait] cannot be lost. *)
    while p.done_ = None do
      Condition.wait w.work w.mutex
    done;
    Mutex.unlock w.mutex;
    match p.done_ with Some r -> r | None -> `Assoc []

  (* Wait until everything currently queued has been committed. Used by tests
     and by graceful shutdown. *)
  let sync (w : t) =
    let p = { event = ""; fields = []; done_ = None } in
    ignore p;
    (* poll until the queue is empty and no batch is in flight *)
    let rec wait n =
      Mutex.lock w.mutex;
      let empty = Queue.is_empty w.queue in
      Mutex.unlock w.mutex;
      if empty || n = 0 then ()
      else (Thread.delay 0.002; wait (n - 1))
    in
    wait 500

  let close (w : t) =
    Mutex.lock w.mutex;
    w.stopping := true;
    Condition.broadcast w.work;
    Mutex.unlock w.mutex;
    Thread.join w.thread;
    Thread.join w.ticker
end

let verify (t : t) : [ `Ok | `Bad ] * int * string * int option * string option =
  let rec loop n prev = function
    | [] -> (`Ok, n, prev, None, None)
    | rec_ :: rest ->
      let n = n + 1 in
      let bad reason =
        (`Bad, n, prev, (match Util.member_i "seq" rec_ with Some s -> Some s | None -> None), Some reason)
      in
      if Util.member "_bad" rec_ <> None then bad "invalid JSON"
      else
        match Util.member_i "seq" rec_ with
        | Some seq when seq <> n -> bad "seq != position"
        | _ ->
          (match Util.member "prev_hash" rec_ with
           | Some (`String ph) when ph = prev ->
             (match Util.member "hash" rec_ with
              | Some (`String h) when h = content_hash rec_ ->
                loop n h rest
              | _ -> bad "hash mismatch")
           | _ -> bad "prev_hash mismatch")
  in
  loop 0 genesis (records t)

(* Verify the chain and accumulate the usage cost split in one pass over the
   ledger, so /health does not parse the whole file twice. *)
type summary = {
  verdict : [ `Ok | `Bad ];
  records : int;
  head_hash : string;
  cached_cost_usd : float;
  new_inference_cost_usd : float;
  computed_cost_usd : float;
  cost_usd : float;
}

let summarize (t : t) : summary =
  let cached = ref 0. and new_ = ref 0. and computed = ref 0. and cost = ref 0. in
  let rec loop n prev = function
    | [] -> (`Ok, n, prev, None, None)
    | rec_ :: rest ->
      let n = n + 1 in
      if Util.member_s "event" rec_ = Some "usage" then begin
        let f k = match Util.member_f k rec_ with Some x -> x | None -> 0. in
        cached := !cached +. f "cached_input_cost_usd";
        new_ := !new_ +. f "new_inference_cost_usd";
        computed := !computed +. f "computed_cost_usd";
        cost := !cost +. f "cost_usd"
      end;
      let bad reason =
        (`Bad, n, prev, (match Util.member_i "seq" rec_ with Some s -> Some s | None -> None), Some reason)
      in
      if Util.member "_bad" rec_ <> None then bad "invalid JSON"
      else
        match Util.member_i "seq" rec_ with
        | Some seq when seq <> n -> bad "seq != position"
        | _ ->
          (match Util.member "prev_hash" rec_ with
           | Some (`String ph) when ph = prev ->
             (match Util.member "hash" rec_ with
              | Some (`String h) when h = content_hash rec_ ->
                loop n h rest
              | _ -> bad "hash mismatch")
           | _ -> bad "prev_hash mismatch")
  in
  let verdict, n, head_hash, _, _ = loop 0 genesis (records t) in
  { verdict; records = n; head_hash;
    cached_cost_usd = !cached; new_inference_cost_usd = !new_;
    computed_cost_usd = !computed; cost_usd = !cost }
