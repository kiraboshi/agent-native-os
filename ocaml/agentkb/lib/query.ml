(** Search query parsing and shaping; see the .mli. *)

type filter = Path of string | Type of string | Kb of string

type t = {
  raw : string;
  terms : string list;
  phrases : string list;
  filters : filter list;
}

let syntax msg = Error (Err.make Err.Query_syntax msg)

let filter_of_prefix = function
  | "path" -> Some (fun v -> Path v)
  | "type" -> Some (fun v -> Type v)
  | "kb" -> Some (fun v -> Kb v)
  | _ -> None

let parse raw =
  let n = String.length raw in
  let terms = ref [] in
  let phrases = ref [] in
  let filters = ref [] in
  let err = ref None in
  let buf = Buffer.create 32 in
  let flush_term () =
    if Buffer.length buf > 0 then (
      terms := Buffer.contents buf :: !terms;
      Buffer.clear buf)
  in
  let i = ref 0 in
  while !i < n && !err = None do
    let c = raw.[!i] in
    if c = ' ' || c = '\t' || c = '\n' || c = '\r' then (
      flush_term ();
      incr i)
    else if c = '"' then (
      flush_term ();
      incr i;
      let start = !i in
      while !i < n && raw.[!i] <> '"' do
        incr i
      done;
      if !i >= n then err := Some "unbalanced quote in query"
      else (
        let phrase = String.sub raw start (!i - start) in
        if String.trim phrase = "" then err := Some "empty phrase in query"
        else phrases := phrase :: !phrases;
        incr i))
    else (
      (* read a bare token *)
      let start = !i in
      while !i < n && raw.[!i] <> ' ' && raw.[!i] <> '\t' && raw.[!i] <> '\n' && raw.[!i] <> '\r' && raw.[!i] <> '"' do
        incr i
      done;
      let tok = String.sub raw start (!i - start) in
      match String.index_opt tok ':' with
      | Some ci when ci > 0 -> (
          let prefix = String.sub tok 0 ci in
          match filter_of_prefix prefix with
          | Some mk ->
              let v = String.sub tok (ci + 1) (String.length tok - ci - 1) in
              if v = "" then err := Some ("empty filter value for " ^ prefix ^ ":")
              else filters := mk v :: !filters
          | None -> Buffer.add_string buf tok)
      | _ -> Buffer.add_string buf tok)
  done;
  flush_term ();
  match !err with
  | Some m -> syntax m
  | None ->
      Ok
        {
          raw;
          terms = List.rev !terms;
          phrases = List.rev !phrases;
          filters = List.rev !filters;
        }

(* BM25_QUERY_FILLER from knowledgeStore.ts:243-258 *)
let filler_words =
  [
    "a"; "an"; "the"; "and"; "or"; "but"; "nor"; "so"; "yet"; "of"; "for"; "to";
    "in"; "on"; "at"; "by"; "with"; "from"; "about"; "into"; "over"; "under";
    "after"; "before"; "between"; "through"; "during"; "without";
    "is"; "are"; "was"; "were"; "be"; "been"; "being"; "am"; "do"; "does"; "did";
    "doing"; "have"; "has"; "had"; "having"; "will"; "would"; "shall"; "should";
    "can"; "could"; "may"; "might"; "must";
    "what"; "which"; "who"; "whom"; "whose"; "when"; "where"; "why"; "how";
    "that"; "this"; "these"; "those"; "there"; "here"; "it"; "its"; "i"; "me";
    "my"; "we"; "us"; "our"; "you"; "your";
    "not"; "no"; "any"; "some"; "all"; "each"; "every"; "both"; "few"; "more";
    "most"; "other"; "such"; "only"; "own"; "same"; "than"; "too"; "very";
    "just"; "also";
  ]

let filler_set = lazy (let t = Hashtbl.create 128 in List.iter (fun w -> Hashtbl.replace t w ()) filler_words; t)

let is_alnum c =
  (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')

let bare_form token =
  let n = String.length token in
  let s = ref 0 in
  while !s < n && not (is_alnum token.[!s]) do
    incr s
  done;
  let e = ref n in
  while !e > !s && not (is_alnum token.[!e - 1]) do
    decr e
  done;
  String.lowercase_ascii (String.sub token !s (!e - !s))

let split_ws s =
  List.filter (fun t -> t <> "") (String.split_on_char ' ' (String.map (fun c -> if c = '\t' || c = '\n' || c = '\r' then ' ' else c) s))

let strip_filler query =
  let tokens = split_ws query in
  let table = Lazy.force filler_set in
  let kept = List.filter (fun tok -> not (Hashtbl.mem table (bare_form tok))) tokens in
  match kept with [] -> query | _ -> String.concat " " kept

let longest_terms query =
  let stripped = strip_filler query in
  let tokens = split_ws stripped in
  if List.length tokens > 3 then
    let sorted =
      List.sort (fun a b -> compare (String.length b) (String.length a)) tokens
    in
    List.filteri (fun i _ -> i < 3) sorted
  else []

let ladder query =
  let stripped = strip_filler query in
  let l = if stripped <> "" then [ stripped ] else [] in
  let sharp = longest_terms query in
  let sharp_s = String.concat " " sharp in
  if sharp <> [] && sharp_s <> stripped then l @ [ sharp_s ] else if l = [] then [ query ] else l

let cut240 s = if String.length s <= 240 then s else String.sub s 0 240

let matches ~content ~query =
  let tokens =
    List.filter (fun t -> String.length t > 1) (split_ws (String.lowercase_ascii query))
  in
  let lines =
    String.split_on_char '\n' content
    |> List.map String.trim
    |> List.filter (fun l -> l <> "")
  in
  let lower_contains line tok =
    let ll = String.lowercase_ascii line in
    let n = String.length ll and m = String.length tok in
    let rec go i = if i + m > n then false else if String.sub ll i m = tok then true else go (i + 1) in
    go 0
  in
  let hits =
    List.filter (fun line -> List.exists (lower_contains line) tokens) lines
    |> (fun l -> List.filteri (fun i _ -> i < 3) l)
    |> List.map cut240
  in
  if hits <> [] then hits else [ cut240 (String.trim content) ]

let question_words =
  [ "how"; "what"; "which"; "who"; "whom"; "whose"; "when"; "where"; "why"; "is";
    "are"; "was"; "were"; "do"; "does"; "did"; "can"; "could"; "should"; "would"; "will" ]

let is_question query =
  let q = String.lowercase_ascii (String.trim query) in
  let tokens = split_ws q in
  if List.length tokens < 4 then false
  else
    match tokens with
    | first :: _ -> List.mem first question_words
    | [] -> false
