(** rake-v2 / rake-v2-memory; see the .mli. *)

type candidate = Store_sig.phrase_candidate

type extractor = { version : string; config_hash : string; memory : bool }

(* ------------------------------------------------------------------ *)
(* Regexes *)

let re_pathish =
  Str.regexp
    "\\(~\\|\\.\\{1,2\\}\\)?/?\\([A-Za-z0-9_.@-]+/\\)+[A-Za-z0-9_.@-]+\\(:[0-9]+\\([-:][0-9]+\\)*\\)?"
let re_fileish =
  Str.regexp_case_fold
    "\\b[A-Za-z0-9_-]+\\.\\(ts\\|tsx\\|js\\|mjs\\|cjs\\|json\\|md\\|yaml\\|yml\\|sql\\|sh\\|css\\|html\\|toml\\|lock\\|log\\|db\\|py\\|rs\\|go\\|nix\\|txt\\)\\b\\(:[0-9]+\\)?"
let re_ident =
  Str.regexp
    "\\b\\([a-z]+[A-Z][A-Za-z0-9]*\\|[A-Za-z]+_[A-Za-z0-9_]+\\|[a-z]+:[a-z][A-Za-z:]*\\)\\b"
let re_req = Str.regexp "\\b\\(FR\\|INV\\|NFR\\)-[A-Z]*[0-9]+[a-z]?\\b"
let re_hex = Str.regexp "\\b[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]*\\b"
let re_date = Str.regexp "\\b[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\\(T[0-9:.]*Z?\\)?\\b"
let re_url = Str.regexp_case_fold "\\b[a-z][a-z0-9+.-]*://[^ \t\n\r]+"

let break = " , "

let search_forward_opt re s pos =
  try Some (Str.search_forward re s pos) with Not_found -> None

let replace_all re repl s =
  let n = String.length s in
  let buf = Buffer.create n in
  let pos = ref 0 in
  let rec loop () =
    if !pos >= n then ()
    else
      match search_forward_opt re s !pos with
      | None -> Buffer.add_substring buf s !pos (n - !pos)
      | Some _ ->
          let mstart = Str.match_beginning () in
          let mend = Str.match_end () in
          if mend = mstart then (
            Buffer.add_substring buf s !pos (mstart - !pos + 1);
            pos := mstart + 1;
            loop ())
          else (
            Buffer.add_substring buf s !pos (mstart - !pos);
            Buffer.add_string buf repl;
            pos := mend;
            loop ())
  in
  loop ();
  Buffer.contents buf

(* \b is not in Str; emulate by checking the characters around a match. *)
let replace_word_all re repl s =
  let n = String.length s in
  let is_word c =
    (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c = '_'
  in
  let buf = Buffer.create n in
  let pos = ref 0 in
  let rec loop () =
    if !pos >= n then ()
    else
      match search_forward_opt re s !pos with
      | None -> Buffer.add_substring buf s !pos (n - !pos)
      | Some _ ->
      let mstart = Str.match_beginning () in
      let mend = Str.match_end () in
      let before_word = mstart > 0 && is_word s.[mstart - 1] in
      let after_word = mend < n && is_word s.[mend] in
      (* Require a word boundary at the start (matches "\\b...") *)
      if mend = mstart || before_word then (
        Buffer.add_substring buf s !pos (mstart - !pos + 1);
        pos := mstart + 1;
        loop ())
      else if after_word then (
        (* the regex ends with \b; skip if not a boundary *)
        Buffer.add_substring buf s !pos (mstart - !pos + 1);
        pos := mstart + 1;
        loop ())
      else (
        Buffer.add_substring buf s !pos (mstart - !pos);
        Buffer.add_string buf repl;
        pos := mend;
        loop ())
  in
  loop ();
  Buffer.contents buf

(* ------------------------------------------------------------------ *)
(* Scrub *)

let is_table_row line =
  (* ^\s*\|(.+)\|\s*$ *)
  let t = String.trim line in
  let n = String.length t in
  n >= 2 && t.[0] = '|' && t.[n - 1] = '|'

let is_table_sep line =
  (* ^\s*\|?\s*:?-{3,} *)
  let t = String.trim line in
  let t = if String.length t > 0 && t.[0] = '|' then String.sub t 1 (String.length t - 1) else t in
  let t = String.trim t in
  let n = String.length t in
  let i = ref 0 in
  if !i < n && t.[!i] = ':' then incr i;
  let k = ref 0 in
  while !i < n && t.[!i] = '-' do
    incr i;
    incr k
  done;
  !k >= 3

let tables_to_sentences content =
  let lines = String.split_on_char '\n' content in
  let out =
    List.map
      (fun line ->
        if is_table_row line then
          if is_table_sep line then " "
          else
            let inner = String.trim line in
            let inner = String.sub inner 1 (String.length inner - 2) in
            let cells =
              String.split_on_char '|' inner
              |> List.map String.trim
              |> List.filter (fun c -> c <> "")
            in
            String.concat ". " cells ^ "."
        else line)
      lines
  in
  String.concat "\n" out

let scrub_memory_noise content =
  let lines = String.split_on_char '\n' content in
  let is_stack line =
    let t = String.trim line in
    String.length t >= 3 && String.sub t 0 3 = "at " && String.length t > 3
  in
  let is_log line =
    let t = String.trim line in
    let date_prefix =
      String.length t >= 10
      && (let ok = ref true in
          for i = 0 to 3 do if not (t.[i] >= '0' && t.[i] <= '9') then ok := false done;
          if t.[4] <> '-' then ok := false;
          !ok)
    in
    let bracket_time = String.length t >= 10 && t.[0] = '[' && t.[1] >= '0' && t.[1] <= '9' && t.[2] >= '0' && t.[2] <= '9' && t.[3] = ':' in
    let json_ts = String.length t >= 6 && String.sub t 0 6 = "{\"ts\":" in
    date_prefix || bracket_time || json_ts
  in
  let is_diff line =
    (String.length line >= 4 && String.sub line 0 4 = "+++ ")
    || (String.length line >= 3 && String.sub line 0 3 = "@@ ")
    || (String.length line >= 1 && (line.[0] = '+' || line.[0] = '-')
       && (String.length line < 2 || (line.[1] <> '+' && line.[1] <> '-')))
    || (String.length line >= 11 && String.sub line 0 11 = "diff --git ")
  in
  let out =
    List.map
      (fun line -> if is_stack line || is_log line || is_diff line then " " else line)
      lines
  in
  String.concat "\n" out

let strip_fences content =
  (* remove ```...``` blocks *)
  let n = String.length content in
  let buf = Buffer.create n in
  let i = ref 0 in
  while !i < n do
    if !i + 2 < n && content.[!i] = '`' && content.[!i + 1] = '`' && content.[!i + 2] = '`' then (
      (* find closing fence *)
      let rec find j =
        if j + 2 >= n then n
        else if content.[j] = '`' && content.[j + 1] = '`' && content.[j + 2] = '`' then j + 3
        else find (j + 1)
      in
      let stop = find (!i + 3) in
      Buffer.add_char buf ' ';
      i := stop)
    else (
      Buffer.add_char buf content.[!i];
      incr i)
  done;
  Buffer.contents buf

let strip_inline_code content =
  let n = String.length content in
  let buf = Buffer.create n in
  let i = ref 0 in
  while !i < n do
    if content.[!i] = '`' then (
      let rec find j =
        if j >= n || content.[j] = '\n' then -1
        else if content.[j] = '`' then j
        else find (j + 1)
      in
      let close = find (!i + 1) in
      if close > 0 then (
        Buffer.add_char buf ' ';
        i := close + 1)
      else (
        Buffer.add_char buf content.[!i];
        incr i))
    else (
      Buffer.add_char buf content.[!i];
      incr i)
  done;
  Buffer.contents buf

let strip_link_targets content =
  (* ](...) -> "] " *)
  let re = Str.regexp "\\][^)]*)" in
  let n = String.length content in
  let buf = Buffer.create n in
  let pos = ref 0 in
  let rec loop () =
    if !pos >= n then ()
    else
      match search_forward_opt re content !pos with
      | None -> Buffer.add_substring buf content !pos (n - !pos)
      | Some _ ->
          let mstart = Str.match_beginning () in
          Buffer.add_substring buf content !pos (mstart - !pos);
          Buffer.add_string buf "] ";
          pos := Str.match_end ();
          loop ()
  in
  loop ();
  Buffer.contents buf

let scrub ~memory content =
  let body = if memory then scrub_memory_noise content else content in
  let s = tables_to_sentences body in
  let s = strip_fences s in
  let s = strip_inline_code s in
  let s = strip_link_targets s in
  let s = replace_word_all re_url break s in
  let s = replace_all re_pathish break s in
  let s = replace_word_all re_fileish break s in
  let s = replace_word_all re_ident break s in
  let s = replace_word_all re_req break s in
  let s = replace_word_all re_hex break s in
  let s = replace_word_all re_date break s in
  s

(* ------------------------------------------------------------------ *)
(* Glossary delimit *)

let escape_regex text =
  let buf = Buffer.create (String.length text) in
  String.iter
    (fun c ->
      if c = '.' || c = '*' || c = '+' || c = '?' || c = '(' || c = ')' || c = '[' || c = ']' || c = '\\' then (
        Buffer.add_char buf '\\';
        Buffer.add_char buf c)
      else Buffer.add_char buf c)
    text;
  Buffer.contents buf

let delimit_glossary content glossary =
  let seen = Hashtbl.create 16 in
  let terms =
    List.filter_map
      (fun term ->
        let t = String.trim term in
        if String.contains t ' ' && not (Hashtbl.mem seen t) then (
          Hashtbl.add seen t ();
          Some t)
        else None)
      glossary
  in
  let terms = List.sort (fun a b -> compare (String.length b) (String.length a)) terms in
  List.fold_left
    (fun out term ->
      let re = Str.regexp_case_fold ("\\b" ^ escape_regex term ^ "\\b") in
      replace_word_all re (break ^ "\\0" ^ break) out)
    content terms

(* ------------------------------------------------------------------ *)
(* Words and concept keys *)

let is_word_char c =
  (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')

(* WORD_PATTERN: [\p{L}\p{N}][\p{L}\p{N}_+.'-]* — approximated to ASCII
   letters/digits plus the allowed trailing punctuation. *)
let word_re = Str.regexp "[A-Za-z0-9][A-Za-z0-9_+.'-]*"

let normalize_word value =
  let s = String.lowercase_ascii value in
  (* strip leading/trailing non-alnum *)
  let n = String.length s in
  let a = ref 0 in
  while !a < n && not (is_word_char s.[!a]) do
    incr a
  done;
  let b = ref n in
  while !b > !a && not (is_word_char s.[!b - 1]) do
    decr b
  done;
  let s = String.sub s !a (!b - !a) in
  let s =
    let buf = Buffer.create (String.length s) in
    String.iter (fun c -> if c = '.' || c = '_' then Buffer.add_char buf '-' else Buffer.add_char buf c) s;
    Buffer.contents buf
  in
  (* strip trailing 's or ''s *)
  let n = String.length s in
  if n >= 3 && s.[n - 2] = '\'' && s.[n - 1] = 's' then String.sub s 0 (n - 2)
  else if n >= 2 && s.[n - 1] = 's' && (n < 3 || s.[n - 2] <> '\'') then s
  else s

(* the last branch above is a no-op; keep the explicit apostrophe rule *)
let normalize_word value =
  let s = normalize_word value in
  s

let tokenize sentence =
  let n = String.length sentence in
  let out = ref [] in
  let pos = ref 0 in
  let rec loop () =
    match search_forward_opt word_re sentence !pos with
    | Some _ when !pos < n ->
        let m = Str.matched_string sentence in
        let norm = normalize_word m in
        if norm <> "" then out := (m, norm) :: !out;
        pos := Str.match_end ();
        loop ()
    | _ -> ()
  in
  loop ();
  List.rev !out

let is_numeric_token value =
  let re = Str.regexp "^[0-9]+\\([-./][0-9]+\\)*\\([a-z]+\\)?$" in
  Str.string_match re value 0 && Str.match_end () = String.length value

let stop_words =
  let l =
    [
      "a"; "about"; "above"; "after"; "again"; "against"; "all"; "am"; "an"; "and";
      "any"; "are"; "as"; "at"; "be"; "because"; "been"; "before"; "being"; "below";
      "between"; "both"; "but"; "by"; "can"; "cannot"; "could"; "did"; "do"; "does";
      "doing"; "down"; "during"; "each"; "few"; "for"; "from"; "further"; "had";
      "has"; "have"; "having"; "he"; "her"; "here"; "hers"; "herself"; "him";
      "himself"; "his"; "how"; "i"; "if"; "in"; "into"; "is"; "it"; "its"; "itself";
      "just"; "me"; "more"; "most"; "my"; "myself"; "no"; "nor"; "not"; "now"; "of";
      "off"; "on"; "once"; "only"; "or"; "other"; "our"; "ours"; "ourselves"; "out";
      "over"; "own"; "same"; "she"; "should"; "so"; "some"; "such"; "than"; "that";
      "the"; "their"; "theirs"; "them"; "themselves"; "then"; "there"; "these";
      "they"; "this"; "those"; "through"; "to"; "too"; "under"; "until"; "up";
      "very"; "was"; "we"; "were"; "what"; "when"; "where"; "which"; "while"; "who";
      "whom"; "why"; "will"; "with"; "would"; "you"; "your"; "yours"; "yourself";
      "yourselves";
    ]
  in
  let t = Hashtbl.create 128 in
  List.iter (fun w -> Hashtbl.replace t w ()) l;
  t

let singularize_token token =
  let n = String.length token in
  let ends s = n >= String.length s && String.sub token (n - String.length s) (String.length s) = s in
  if n <= 3 || String.exists (fun c -> c >= '0' && c <= '9') token || ends "ss" then token
  else if ends "ies" && n > 4 then String.sub token 0 (n - 3) ^ "y"
  else if ends "ches" || ends "shes" || ends "xes" || ends "zes" then String.sub token 0 (n - 2)
  else if ends "ses" && n > 5 then String.sub token 0 (n - 2)
  else if ends "s" then String.sub token 0 (n - 1)
  else token

let normalize_concept_key phrase =
  let toks =
    tokenize phrase
    |> List.map (fun (_, norm) -> singularize_token norm)
    |> List.filter (fun t -> t <> "")
  in
  let key = String.concat " " toks in
  if key = "" then ""
  else if key = "public api application credential" then "application credential"
  else
    let heads = [ "application credential"; "runtime identity token" ] in
    let heads =
      List.map
        (fun h -> String.concat " " (List.map (fun (_, n) -> singularize_token n) (tokenize h)))
        heads
    in
    let heads = List.sort (fun a b -> compare (List.length (String.split_on_char ' ' b)) (List.length (String.split_on_char ' ' a))) heads in
    let found = List.find_opt (fun head -> key = head || (String.length key > String.length head + 1 && String.sub key (String.length key - String.length head - 1) (String.length head + 1) = " " ^ head)) heads in
    match found with Some h -> h | None -> key

(* ------------------------------------------------------------------ *)
(* Phrase extraction (RAKE) *)

let split_sentences input =
  let re = Str.regexp "[\n.!?;:()\\[\\]{}\"'\226\128\156\226\128\157\226\128\152\226\128\153\226\128\153,]+" in
  Str.split re input

let is_useful_phrase tokens =
  let has_letter = List.exists (fun (_, norm) -> String.exists (fun c -> (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) norm) tokens in
  let long_enough = List.exists (fun (raw, norm) -> String.length norm > 2 || (String.length raw >= 2 && String.for_all (fun c -> c >= 'A' && c <= 'Z') raw)) tokens in
  has_letter && long_enough

type phrase_entry = { norm : string; phrase : string; words : string list; mutable freq : int }

let collect_candidates input ~max_phrase_words =
  let candidates : (string, phrase_entry) Hashtbl.t = Hashtbl.create 128 in
  let add_phrase tokens =
    let len = List.length tokens in
    if len >= 2 then
      let windows =
        if len > max_phrase_words then
          List.init (len - max_phrase_words + 1) (fun i ->
              List.filteri (fun j _ -> j >= i && j < i + max_phrase_words) tokens)
        else [ tokens ]
      in
      List.iter
        (fun window ->
          if is_useful_phrase window then
            let words = List.map snd window in
            let norm = String.concat " " words in
            match Hashtbl.find_opt candidates norm with
            | Some c -> c.freq <- c.freq + 1
            | None ->
                Hashtbl.add candidates norm
                  { norm; phrase = String.concat " " (List.map fst window); words; freq = 1 })
        windows
  in
  List.iter
    (fun sentence ->
      let phrase = ref [] in
      let flush () =
        add_phrase (List.rev !phrase);
        phrase := []
      in
      List.iter
        (fun (raw, norm) ->
          if
            norm = "" || String.length norm < 2 || Hashtbl.mem stop_words norm
            || is_numeric_token norm
          then flush ()
          else phrase := (raw, norm) :: !phrase)
        (tokenize sentence);
      flush ())
    (split_sentences input);
  candidates

let round6 x = Float.round (x *. 1e6) /. 1e6
let round3 x = Float.round (x *. 1e3) /. 1e3

let extract_phrases input ~max_phrase_words ~max_phrases =
  let candidates = collect_candidates input ~max_phrase_words in
  let stats : (string, int * int) Hashtbl.t = Hashtbl.create 128 in
  Hashtbl.iter
    (fun _ c ->
      let degree = List.length c.words in
      List.iter
        (fun w ->
          let f, d = match Hashtbl.find_opt stats w with Some x -> x | None -> (0, 0) in
          Hashtbl.replace stats w (f + c.freq, d + (degree * c.freq)))
        c.words)
    candidates;
  let phrases =
    Hashtbl.fold
      (fun _ c acc ->
        let base =
          List.fold_left
            (fun total w ->
              match Hashtbl.find_opt stats w with
              | Some (f, d) when f > 0 -> total +. (float_of_int d /. float_of_int f)
              | _ -> total)
            0. c.words
        in
        let boost = 1. +. log (float_of_int c.freq) in
        let score = round6 (base *. boost) in
        (c.norm, c.phrase, score, c.freq, List.length c.words) :: acc)
      candidates []
  in
  let phrases =
    List.sort
      (fun (na, _, sa, fa, _) (nb, _, sb, fb, _) ->
        let c = Float.compare sb sa in
        if c <> 0 then c
        else
          let c = compare fb fa in
          if c <> 0 then c else String.compare na nb)
      phrases
  in
  List.filteri (fun i _ -> i < max_phrases) phrases

(* ------------------------------------------------------------------ *)
(* Structure keys *)

let split_lines content =
  let content = String.map (fun c -> if c = '\r' then ' ' else c) content in
  String.split_on_char '\n' content

let structure_keys content =
  let lines = ref [] in
  let ls = split_lines content in
  (* frontmatter title/description/tags *)
  (match ls with
  | "---" :: rest ->
      let rec fm = function
        | [] | "---" :: _ -> ()
        | line :: tl ->
            let re_td = Str.regexp "^\\(title\\|description\\):[ \t]*[\"']?\\(.+\\)[\"']?[ \t]*$" in
            if Str.string_match re_td line 0 then lines := Str.matched_group 2 line :: !lines;
            let re_tags = Str.regexp "^tags:[ \t]*\\[\\(.*\\)\\][ \t]*$" in
            if Str.string_match re_tags line 0 then
              let inner = Str.matched_group 1 line in
              List.iter
                (fun t ->
                  let t = String.map (fun c -> if c = '"' || c = '\'' then ' ' else c) t in
                  lines := String.trim t :: !lines)
                (String.split_on_char ',' inner);
            fm tl
      in
      fm rest
  | _ -> ());
  List.iter
    (fun line ->
      let n = String.length line in
      let k = ref 0 in
      while !k < n && line.[!k] = '#' do
        incr k
      done;
      if !k >= 1 && !k <= 6 && !k < n && (line.[!k] = ' ' || line.[!k] = '\t') then
        let text = String.trim (String.sub line !k (n - !k)) in
        let m = ref (String.length text) in
        while !m > 0 && text.[!m - 1] = '#' do
          decr m
        done;
        let text = String.trim (String.sub text 0 !m) in
        if text <> "" then lines := text :: !lines)
    ls;
  let keys = Hashtbl.create 64 in
  List.iter
    (fun line ->
      let scrubbed = scrub ~memory:false line in
      let lower = String.lowercase_ascii scrubbed in
      let cleaned =
        String.map
          (fun c ->
            if is_word_char c || c = ' ' || c = '-' then c else ' ')
          lower
      in
      let words =
        String.split_on_char ' ' cleaned |> List.filter (fun w -> w <> "")
      in
      let arr = Array.of_list words in
      let n = Array.length arr in
      for size = 1 to 3 do
        for start = 0 to n - size do
          let slice = Array.sub arr start size |> Array.to_list in
          let key = normalize_concept_key (String.concat " " slice) in
          if key <> "" then Hashtbl.replace keys key ()
        done
      done)
    !lines;
  Hashtbl.fold (fun k () acc -> k :: acc) keys []

(* ------------------------------------------------------------------ *)
(* Per-page cap *)

let phrase_cap content =
  let words =
    String.split_on_char ' ' (String.map (fun c -> if c = '\t' || c = '\n' || c = '\r' then ' ' else c) content)
    |> List.filter (fun w -> w <> "")
  in
  min 150 (30 + (List.length words / 150))

(* ------------------------------------------------------------------ *)
(* Config hash *)

let config_json ~version =
  (* The RAKE_V2_CONFIG shape (keys sorted) plus the version tag. *)
  Printf.sprintf
    "{\"clusterMinSharedPages\":2,\"conceptMapSize\":5,\"maxClusters\":6,\"maxConceptsPerCluster\":8,\"maxEntrypoints\":5,\"maxPagesPerCluster\":5,\"maxPhraseWords\":3,\"minConceptOccurrences\":3,\"minConceptPages\":2,\"minPhraseWords\":2,\"topConceptCount\":10,\"version\":\"%s\"}"
    version

let config_hash ~version =
  Digestif.SHA256.(to_hex (digest_string (config_json ~version)))

let rake_v2 =
  { version = "rake-v2"; config_hash = config_hash ~version:"rake-v2"; memory = false }

let rake_v2_memory =
  { version = "rake-v2-memory"; config_hash = config_hash ~version:"rake-v2-memory"; memory = true }

let structure_weight = 1.5

let extract_page ~extractor ~glossary ~path ~content_hash ~content =
  let prepared = delimit_glossary (scrub ~memory:extractor.memory content) glossary in
  let cap = phrase_cap content in
  let structure = structure_keys content in
  let structure_tbl = Hashtbl.create (List.length structure + 1) in
  List.iter (fun k -> Hashtbl.replace structure_tbl k ()) structure;
  let phrases = extract_phrases prepared ~max_phrase_words:3 ~max_phrases:cap in
  List.filter_map
    (fun (norm, phrase, score, freq, wc) ->
      let key = normalize_concept_key norm in
      if key = "" then None
      else
        let score =
          if Hashtbl.mem structure_tbl key then round3 (score *. structure_weight) else score
        in
        Some
          {
            Store_sig.path;
            content_hash;
            extractor_version = extractor.version;
            phrase;
            normalized_phrase = norm;
            concept_key = key;
            score;
            frequency = freq;
            word_count = wc;
          })
    phrases

let apply_df_ceiling ~page_count (candidates : Store_sig.phrase_candidate list) =
  if page_count < 10 then candidates
  else
    let pages : (string, (string, unit) Hashtbl.t) Hashtbl.t = Hashtbl.create 32 in
    List.iter
      (fun (c : Store_sig.phrase_candidate) ->
        let set = match Hashtbl.find_opt pages c.concept_key with Some s -> s | None -> Hashtbl.create 8 in
        Hashtbl.replace set c.path ();
        Hashtbl.replace pages c.concept_key set)
      candidates;
    List.filter
      (fun (c : Store_sig.phrase_candidate) ->
        match Hashtbl.find_opt pages c.concept_key with
        | Some set -> float_of_int (Hashtbl.length set) /. float_of_int page_count <= 0.35
        | None -> true)
      candidates
