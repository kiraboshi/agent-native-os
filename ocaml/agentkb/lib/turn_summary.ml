(** Deterministic, extractive summaries of session-memory turns.

    No model is called: the summary is a bounded, reproducible function of the
    stored turn text, so rebuilding a base never changes it and the wake's
    cover stays deterministic (the same property as discovery).

    A summary is one line: the request gist (first sentence, trimmed) plus the
    response gist (the first substantive sentence of the answer, or the
    request echoed when the response is empty). It is the "what was this
    turn about" view for orienting a new agent — the verbatim newest turns
    remain the "what exactly was said" view. *)

type summary = {
  gist : string;        (* one-line summary, bounded *)
  request : string;     (* first sentence of the request *)
  response : string;    (* first substantive sentence of the response *)
  words : string list;  (* distinctive lowercase tokens, for matching/rendering *)
}

let gist_max = 220
let sentence_max = 140

let is_space c = c = ' ' || c = '\t' || c = '\n' || c = '\r'

(** UTF-8-safe prefix (mirrors Reducer.utf8_prefix). *)
let utf8_prefix (s : string) (max : int) : string =
  let n = String.length s in
  if n <= max then s
  else if max <= 0 then ""
  else
    let is_cont c = Char.code c land 0xc0 = 0x80 in
    let utf8_lead c =
      let b = Char.code c in
      if b < 0x80 then 1
      else if b land 0xe0 = 0xc0 then 2
      else if b land 0xf0 = 0xe0 then 3
      else if b land 0xf8 = 0xf0 then 4
      else 1
    in
    let cut = ref max in
    while !cut > 0 && is_cont s.[!cut - 1] do decr cut done;
    if !cut = 0 then String.sub s 0 max
    else
      let lead = s.[!cut - 1] in
      let need = utf8_lead lead in
      if need = 1 then String.sub s 0 !cut
      else if max - (!cut - 1) >= need then String.sub s 0 max
      else String.sub s 0 (!cut - 1)

let collapse_ws (s : string) : string =
  let b = Buffer.create (String.length s) in
  let pending = ref false in
  String.iter
    (fun c ->
      if is_space c then pending := true
      else (
        if !pending && Buffer.length b > 0 then Buffer.add_char b ' ';
        pending := false;
        Buffer.add_char b c))
    s;
  Buffer.contents b

(** Lines that are noise in a turn (stack frames, diffs, fences, log
    timestamps) are dropped before summarising, like the memory extractor's
    scrub. *)
let is_noise_line (l : string) : bool =
  let t = String.trim l in
  t = ""
  || (String.length t >= 3 && (t.[0] = '`' && t.[1] = '`' && t.[2] = '`'))
  || String.starts_with ~prefix:"at " t
  || String.starts_with ~prefix:"    at " t
  || String.starts_with ~prefix:"diff --git" t
  || String.starts_with ~prefix:"+++ " t
  || String.starts_with ~prefix:"--- " t
  || String.starts_with ~prefix:"@@ " t
  || (String.length t > 0 && (t.[0] = '+' || t.[0] = '-') && String.contains t ' ')
  || String.starts_with ~prefix:"<" t
  || String.starts_with ~prefix:"{" t
  || String.starts_with ~prefix:"[" t

let clean_lines (s : string) : string list =
  (* Drop fenced code blocks whole, then noise lines. *)
  let in_fence = ref false in
  let kept =
    List.filter
      (fun l ->
        let t = String.trim l in
        if String.length t >= 3 && t.[0] = '`' && t.[1] = '`' && t.[2] = '`' then (
          in_fence := not !in_fence;
          false)
        else not !in_fence)
      (String.split_on_char '\n' s)
  in
  List.filter (fun l -> not (is_noise_line l)) kept

(** Split a cleaned paragraph into sentences (terminator + whitespace). *)
let sentences (text : string) : string list =
  let n = String.length text in
  let out = ref [] in
  let start = ref 0 in
  for i = 0 to n - 1 do
    let c = text.[i] in
    if (c = '.' || c = '!' || c = '?') && (i + 1 = n || is_space text.[i + 1]) then (
      let s = String.trim (String.sub text !start (i + 1 - !start)) in
      if s <> "" then out := s :: !out;
      start := i + 1)
  done;
  let rest = String.trim (String.sub text !start (n - !start)) in
  if rest <> "" then out := rest :: !out;
  List.rev !out

(** Sentences that are process narration rather than content: a plan or a
    preamble before the actual answer ("I'll look at…", "Let me check…",
    "Before answering, let me verify…"). *)
let is_preamble (s : string) : bool =
  let t = String.lowercase_ascii (String.trim s) in
  let starts = [ "i'll "; "i will "; "let me "; "let's "; "before "; "first, "; "first i "; "now i "; "next, "; "checking "; "looking " ] in
  List.exists (fun p -> String.starts_with ~prefix:p t) starts

let clip (s : string) (max : int) : string =
  if String.length s <= max then s
  else String.trim (utf8_prefix s max) ^ "…"

(** The first substantive sentence of [s]: skip preamble sentences; if every
    sentence is preamble, keep the first one. *)
let first_sentence (s : string) (max : int) : string =
  let text = collapse_ws (String.concat " " (clean_lines s)) in
  let ss = sentences text in
  let pick =
    match List.find_opt (fun x -> not (is_preamble x)) ss with
    | Some x -> x
    | None -> ( match ss with x :: _ -> x | [] -> text)
  in
  clip (String.trim pick) max

(** A short list of distinctive lowercase tokens (identifiers, paths,
    numbers) from the turn — used for cheap matching and for rendering hints. *)
let distinctive_words (s : string) : string list =
  let b = Buffer.create 16 in
  let out = ref [] in
  let seen = Hashtbl.create 16 in
  let flush () =
    let w = Buffer.contents b in
    Buffer.clear b;
    if String.length w >= 4 && String.length w <= 40 then (
      let lw = String.lowercase_ascii w in
      if not (Hashtbl.mem seen lw) then (
        Hashtbl.replace seen lw ();
        out := lw :: !out))
  in
  String.iter
    (fun c ->
      if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
         || c = '_' || c = '-' || c = '/' || c = '.'
      then Buffer.add_char b c
      else flush ())
    s;
  flush ();
  List.rev !out

(** Split the stored turn document into its request and response. *)
let split_request_response (content : string) : string * string =
  let prefix = "## Request\n\n" in
  let marker = "\n\n## Response\n\n" in
  let body = if String.starts_with ~prefix content then String.sub content (String.length prefix) (String.length content - String.length prefix) else content in
  let rec find i =
    if i + String.length marker > String.length body then None
    else if String.sub body i (String.length marker) = marker then Some i
    else find (i + 1)
  in
  match find 0 with
  | Some i -> (String.sub body 0 i, String.sub body (i + String.length marker) (String.length body - i - String.length marker))
  | None -> (body, "")

let summarize (content : string) : summary =
  let request_text, response_text = split_request_response content in
  let request = first_sentence request_text sentence_max in
  let response = first_sentence response_text sentence_max in
  let gist =
    match (request, response) with
    | r, "" -> r
    | "", r -> r
    | r, s when String.equal r s -> r
    | r, s -> r ^ " — " ^ s
  in
  let gist =
    if String.length gist <= gist_max then gist
    else String.trim (utf8_prefix gist gist_max) ^ "…"
  in
  {
    gist;
    request;
    response;
    words = distinctive_words (request_text ^ " " ^ response_text);
  }

let summary_to_json (s : summary) : Yojson.Safe.t =
  `Assoc
    [
      ("gist", `String s.gist);
      ("request", `String s.request);
      ("response", `String s.response);
      ("words", `List (List.map (fun w -> `String w) (List.filteri (fun i _ -> i < 12) s.words)));
    ]
