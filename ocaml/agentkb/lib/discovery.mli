(** Deterministic discovery snapshot from phrase candidates (spec §3.3,
    K23). Pure. *)

type input = {
  extractor_version : string;
  config_hash : string;
  content_revision : string option;
  page_count : int;
  glossary : string list;
  candidates : Store_sig.phrase_candidate list;
}

(** The snapshot fields: catalog, top concepts, concept map, clusters,
    entrypoints (each a JSON value in the shape the Decodex pipeline emits).
    [content_revision] is the sha256 over the candidates when the caller
    does not pass one. *)
val build : input -> Store_sig.snapshot

(** sha256 of the canonical JSON of the extractor version + glossary. *)
val config_hash : extractor_version:string -> glossary:string list -> string

(** sha256 over candidates: [path:contentHash:normalizedPhrase:score:frequency]
    joined by ["|"] (Decodex knowledgeStore content_revision). *)
val content_revision : Store_sig.phrase_candidate list -> string

(** Normalise a phrase to its concept key (same as [Extractor]). *)
val normalize_key : string -> string
