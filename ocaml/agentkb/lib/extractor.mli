(** Discovery extractors `rake-v2` and `rake-v2-memory` (spec §3.3, K23–K24).
    Pure and deterministic.

    Pipeline per page: scrub noise, delimit glossary terms, RAKE phrases
    (2–3 words, per-page cap [min(150, 30 + words/150)]), concept key
    normalisation, structure weighting (headings and OKF title/description/
    tags ×1.5). The snapshot step aggregates candidates: a concept needs
    ≥ 3 occurrences on ≥ 2 pages; document-frequency ceiling 35% once the
    base has ≥ 10 pages; glossary terms mark catalog concepts canonical. *)

type candidate = Store_sig.phrase_candidate

(** One extractor configuration. *)
type extractor = {
  version : string;
  config_hash : string;
  memory : bool;
}

val rake_v2 : extractor
val rake_v2_memory : extractor

(** [extract_page ~extractor ~glossary ~path ~content_hash ~content] —
    phrase candidates of one page. *)
val extract_page :
  extractor:extractor ->
  glossary:string list ->
  path:string ->
  content_hash:string ->
  content:string ->
  candidate list

(** Scrub page text for RAKE ([memory:true] adds stack/log/diff removal). *)
val scrub : memory:bool -> string -> string

(** Normalise a phrase to its concept key (singularised tokens, aliases,
    known heads). *)
val normalize_concept_key : string -> string

(** Per-page phrase cap from the content's word count. *)
val phrase_cap : string -> int

(** Concept keys of a page's structural text (headings, OKF title/
    description/tags). *)
val structure_keys : string -> string list

(** Drop candidates whose concept key appears on more than 35% of pages
    (only when the base has at least 10 pages). *)
val apply_df_ceiling : page_count:int -> candidate list -> candidate list
