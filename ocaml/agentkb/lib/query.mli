(** Search query parsing and shaping (spec §5.2.1, §5.2.4, K26). Pure.

    Grammar: bare terms (BM25 query, filler-stripped), ["phrase"] (exact
    phrase), and filters [path:<prefix>], [type:<type>], [kb:<name>]. Filters
    are AND-ed. An unrecognised [prefix:] is a bare term (a URL or a
    [thread:…] handle stays a term). Unbalanced quotes or an empty filter
    value are [Err.Query_syntax]. *)

type filter = Path of string | Type of string | Kb of string

type t = {
  raw : string;
  terms : string list;       (** bare terms, in order *)
  phrases : string list;     (** quoted phrases, in order *)
  filters : filter list;     (** AND-ed, in order *)
}

(** Parse a query string. *)
val parse : string -> (t, Err.t) result

(** Filler-stripped query text for BM25 (bare terms and quoted phrases joined
    with spaces; a query that strips to nothing is kept as-is). *)
val strip_filler : string -> string

(** On zero hits, the sharp fallback: the three longest tokens of the
    stripped query when it has more than three tokens. *)
val longest_terms : string -> string list

(** The BM25 ladder: stripped query first, then [longest_terms] when it
    differs. *)
val ladder : string -> string list

(** Up to 3 trimmed lines containing a query token longer than one
    character, each cut to 240 chars; otherwise the first 240 chars of the
    content. *)
val matches : content:string -> query:string -> string list

(** True for a question-shaped query of >= 4 tokens (echo demotion). *)
val is_question : string -> bool
