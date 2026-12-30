(** Shared deterministic turn reducer (SPEC §3.1, §3.1.1). All adapters feed
    the same [Harness_sig.event] stream here.

    - A human [User] ([injected = false]) opens a turn.
    - [Turn_start]/[Turn_end] bracket turns where the harness has them
      (codex, dsh); a turn bracket with no human message is dropped (empty
      request), and a [Turn_end] final report overrides the last assistant
      text of its turn.
    - [Assistant] text joins the open turn; chunks sharing a [message_id]
      concatenate.
    - Redaction runs before bounding (K34); bounds are request 6 KiB and
      response 10 KiB (K35); a thread keeps its 400 most recent turns.
    - Automated threads keep the request and the final report only. *)

module S = Harness_sig

type limits = {
  request_bytes : int;
  response_bytes : int;
  turns_per_thread : int;
}

let default_limits = { request_bytes = 6 * 1024; response_bytes = 10 * 1024; turns_per_thread = 400 }

type draft_turn = {
  mutable request : string list;
  mutable assistant : (string option * string) list;  (* (message id, text), in order *)
  mutable final_ : string option;
  mutable started_at : string option;
  mutable completed_at : string option;
  mutable model : string option;
  mutable provider : string option;
}

type state = {
  mutable header : S.header option;
  mutable title : string option;
  mutable current : draft_turn option;
  mutable drafts : draft_turn list;  (* reversed: newest first *)
  mutable model : string option;     (* the harness's current model (Model events) *)
  mutable provider : string option;
}

let empty_state () =
  { header = None; title = None; current = None; drafts = []; model = None; provider = None }

let assistant_texts (d : draft_turn) : string list = List.map snd d.assistant

let last_assistant (d : draft_turn) : string =
  match List.rev d.assistant with (_, x) :: _ -> x | [] -> ""

(** Redaction seam: the pure-core module [Agentkb.Redact] provides
    [redact : string -> string * (string * int) list]; the integrator wires
    it with [set_redactor Agentkb.Redact.redact]. Until then text is stored
    unredacted — callers must wire it before running a sync. *)
let redactor : (string -> string * (string * int) list) ref = ref (fun s -> (s, []))

let set_redactor (f : string -> string * (string * int) list) : unit = redactor := f

let redact (s : string) : string * (string * int) list = !redactor s

let merge_counts (a : (string * int) list) (b : (string * int) list) : (string * int) list =
  List.fold_left
    (fun acc (k, n) ->
      if n = 0 then acc
      else
        match List.assoc_opt k acc with
        | Some m -> (k, m + n) :: List.remove_assoc k acc
        | None -> (k, n) :: acc)
    a b

(* ---- UTF-8-safe byte bounding (Decodex `bound`) ---- *)

let is_cont c = Char.code c land 0xc0 = 0x80

let utf8_lead c =
  let b = Char.code c in
  if b < 0x80 then 1
  else if b land 0xe0 = 0xc0 then 2
  else if b land 0xf0 = 0xe0 then 3
  else if b land 0xf8 = 0xf0 then 4
  else 1

(* Cut [s] to at most [max] bytes without splitting a UTF-8 sequence; a lead
   byte whose continuation bytes were cut off is dropped too. *)
let utf8_prefix (s : string) (max : int) : string =
  let n = String.length s in
  if n <= max then s
  else if max <= 0 then ""
  else
    let cut = ref max in
    while !cut > 0 && is_cont s.[!cut - 1] do
      decr cut
    done;
    if !cut = 0 then String.sub s 0 max
    else
      let lead = s.[!cut - 1] in
      let need = utf8_lead lead in
      if need = 1 then String.sub s 0 !cut
      else if max - (!cut - 1) >= need then String.sub s 0 max
      else String.sub s 0 (!cut - 1)

let bound (text : string) (max : int) : string =
  let len = String.length text in
  if len <= max then text
  else
    let cut = utf8_prefix text max in
    Printf.sprintf "%s\n…[truncated %d bytes]" cut (len - String.length cut)

(** The response within its bound: the final report is kept whole (up to the
    bound) and the commentary before it is cut first. *)
let fit_response (commentary : string) (final_ : string) (max : int) : string =
  if commentary = "" then bound final_ max
  else
    let whole = String.trim (commentary ^ "\n\n" ^ final_) in
    if String.length whole <= max || final_ = "" then bound whole max
    else
      let kept = bound final_ max in
      let room = max - String.length kept - 64 in
      if room > 256 then bound commentary room ^ "\n\n" ^ kept else kept

(** First non-empty line of the request, cut to 120 characters. *)
let title_of_request (request : string) : string =
  let first =
    List.find_map
      (fun l ->
        let t = String.trim l in
        if t = "" then None else Some t)
      (String.split_on_char '\n' request)
  in
  let line = Option.value first ~default:"" in
  let buf = Buffer.create 120 in
  let chars = ref 0 in
  let n = String.length line in
  let i = ref 0 in
  while !i < n && !chars < 120 do
    let len = min (utf8_lead line.[!i]) (n - !i) in
    Buffer.add_substring buf line !i len;
    i := !i + len;
    incr chars
  done;
  Buffer.contents buf

type turn = {
  thread_id : string;
  engine : S.engine;
  index : int;                       (* 1-based, after slicing *)
  request : string;
  response : string;
  started_at : string option;
  completed_at : string option;
  model : string option;
  provider : string option;
  cwd : string option;
  origin : S.origin;
  parent_thread_id : string option;
  title : string;                    (* the turn's title: first request line, <= 120 chars *)
  header_title : string option;      (* the thread title (last Title event), when the harness has one *)
  redactions : (string * int) list;
  transcript : string;
}

let json_opt = function None -> `Null | Some s -> `String s

(** The stored document: [## Request\n\n…\n\n## Response\n\n…\n]. *)
let turn_doc ?(project : string option = None) ~(transcript : string) (t : turn) : Store_sig.turn_doc =
  let content = "## Request\n\n" ^ t.request ^ "\n\n## Response\n\n" ^ t.response ^ "\n" in
  (* search_doc.content_hash is the bare hex digest (K17: the address is
     "sha256:<hex>" built by Content_address.address_of_hash from this hex). *)
  let hash = Digestif.SHA256.(to_hex (digest_string content)) in
  let metadata =
    `Assoc
      [
        ("threadId", `String t.thread_id);
        ("index", `Int t.index);
        ("engine", `String (S.engine_to_string t.engine));
        ("origin", `String (S.origin_to_string t.origin));
        ("model", json_opt t.model);
        ("provider", json_opt t.provider);
        ("cwd", json_opt t.cwd);
        ("project", json_opt project);
        ("startedAt", json_opt t.started_at);
        ("completedAt", json_opt t.completed_at);
        ("redactions", `Assoc (List.map (fun (k, n) -> (k, `Int n)) t.redactions));
        ("parentThreadId", json_opt t.parent_thread_id);
        ("title", `String t.title);
        ("headerTitle", json_opt t.header_title);
        ("transcript", `String transcript);
      ]
  in
  {
    Store_sig.path = Printf.sprintf "threads/%s/turn-%d" t.thread_id t.index;
    title = t.title;
    content;
    content_hash = hash;
    metadata;
  }

type finished = { request : string; response : string; redactions : (string * int) list }

(** [finish] (Decodex `finish`): redact, then bound. [None] when the request
    is empty. *)
let finish ~(limits : limits) ~(automated : bool) (d : draft_turn) : finished option =
  let request = String.trim (String.concat "\n\n" d.request) in
  if request = "" then None
  else
    let final_ =
      String.trim (match d.final_ with Some f -> f | None -> last_assistant d)
    in
    let commentary =
      if automated then ""
      else
        let seen = Hashtbl.create 8 in
        let parts =
          List.filter_map
            (fun text ->
              let t = String.trim text in
              if t = "" || t = final_ || Hashtbl.mem seen t then None
              else (
                Hashtbl.replace seen t ();
                Some t))
            (assistant_texts d)
        in
        String.trim (String.concat "\n\n" parts)
    in
    let r_req, c_req = redact request in
    let r_com, c_com = redact commentary in
    let r_fin, c_fin = redact final_ in
    let redactions = merge_counts (merge_counts c_req c_com) c_fin in
    Some
      {
        request = bound r_req limits.request_bytes;
        response = fit_response r_com r_fin limits.response_bytes;
        redactions;
      }

let start_turn (st : state) ~at ~model ~provider =
  let d =
    { request = []; assistant = []; final_ = None; started_at = at; completed_at = None; model; provider }
  in
  st.drafts <- d :: st.drafts;
  st.current <- Some d;
  d

let open_turn (st : state) ~at ~model ~provider =
  match st.current with
  | Some d -> d
  | None ->
      let model = match model with Some _ -> model | None -> st.model in
      let provider = match provider with Some _ -> provider | None -> st.provider in
      start_turn st ~at ~model ~provider

(* Close the open turn; a bracket-opened turn without a request is dropped. *)
let close_turn (st : state) =
  match st.current with
  | None -> ()
  | Some d ->
      if d.request = [] then st.drafts <- List.filter (fun x -> x != d) st.drafts;
      st.current <- None

let step (st : state) (ev : S.event) : unit =
  match ev with
  | Header h -> st.header <- Some h
  | Title t ->
      let t = String.trim t in
      if t <> "" then st.title <- Some t
  | Model { model; provider } ->
      (* the model the harness selected: applies to turns opened from now on *)
      (match model with Some _ -> st.model <- model | None -> ());
      (match provider with Some _ -> st.provider <- provider | None -> ())
  | Turn_start { at } ->
      close_turn st;
      ignore (start_turn st ~at ~model:st.model ~provider:st.provider)
  | Turn_end { at; final } -> (
      match st.current with
      | None -> ()
      | Some d ->
          (match final with
          | Some f when String.trim f <> "" ->
              (* the explicit final report replaces the last assistant text *)
              d.final_ <- Some f;
              (match List.rev d.assistant with _ :: rest -> d.assistant <- List.rev rest | [] -> ())
          | _ -> ());
          (match at with Some a -> d.completed_at <- Some a | None -> ());
          close_turn st)
  | User { at; text; injected } ->
      (* a human User always opens a new turn (a steer is its own prompt,
         as in Decodex's dsh mirror); injected harness text is ignored *)
      if (not injected) && String.trim text <> "" then (
        (* inside a bracket turn (Turn_start) the bracket's start time stands *)
        let bracket_at = match st.current with Some d -> d.started_at | None -> None in
        close_turn st;
        let d = start_turn st ~at:bracket_at ~model:st.model ~provider:st.provider in
        (match d.started_at with Some _ -> () | None -> d.started_at <- at);
        d.request <- d.request @ [ text ])
  | Assistant { at; text; model; provider; message_id } ->
      if String.trim text <> "" then (
        let d = open_turn st ~at ~model ~provider in
        if d.model = None then d.model <- model;
        if d.provider = None then d.provider <- provider;
        (match message_id with
        | Some id when id <> "" -> (
            match d.assistant with
            | (Some id', prev) :: rest when id = id' ->
                d.assistant <- (Some id, prev ^ text) :: rest
            | _ -> d.assistant <- d.assistant @ [ (Some id, text) ])
        | _ -> d.assistant <- d.assistant @ [ (None, text) ]);
        match at with Some a -> d.completed_at <- Some a | None -> ())

(** Reduce one thread's event stream into turns. [origin] is the thread's
    resolved origin; [transcript] the source key recorded on each turn. *)
let reduce ~(engine : S.engine) ~(origin : S.origin) ~(transcript : string)
    ?(limits : limits = default_limits) (events : S.event Seq.t) : turn list =
  let st = empty_state () in
  Seq.iter (step st) events;
  close_turn st;
  let automated = S.is_automated_origin origin in
  let header = st.header in
  let thread_id = match header with Some h -> h.thread_id | None -> "" in
  let parent_thread_id = match header with Some h -> h.parent_thread_id | None -> None in
  let cwd = match header with Some h -> h.cwd | None -> None in
  let finished =
    List.filter_map
      (fun d ->
        match finish ~limits ~automated d with
        | None -> None
        | Some f -> Some (d, f))
      (List.rev st.drafts)
  in
  let n = List.length finished in
  let skip = max 0 (n - limits.turns_per_thread) in
  let kept = List.filteri (fun i _ -> i >= skip) finished in
  List.mapi
    (fun i ((d, f) : draft_turn * finished) ->
      {
        thread_id;
        engine;
        index = i + 1;
        request = f.request;
        response = f.response;
        started_at = d.started_at;
        completed_at = d.completed_at;
        model = d.model;
        provider = d.provider;
        cwd;
        origin;
        parent_thread_id;
        title = title_of_request f.request;
        header_title = st.title;
        redactions = f.redactions;
        transcript;
      })
    kept

(** Turn docs for one thread (paths [threads/<threadId>/turn-<n>]). *)
let turn_docs ~(engine : S.engine) ~(origin : S.origin) ~(transcript : string)
    ?(project : string option = None)
    ?(limits : limits = default_limits) (events : S.event Seq.t) : Store_sig.turn_doc list =
  List.map (turn_doc ~project ~transcript) (reduce ~engine ~origin ~transcript ~limits events)
