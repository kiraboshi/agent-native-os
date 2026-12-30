(** Per-page hypertext documents, link resolution, backlinks and entrypoints
    (spec K22, hypertext-v1). Pure. *)

type page_input = { path : string; content : string }

type heading = { level : int; text : string; anchor : string; line : int }

type doc = {
  path : string;
  title : string option;
  content_hash : string;  (** bare 64-hex sha256 of the content *)
  byte_length : int;
  word_count : int;
  heading_count : int;
  headings : Yojson.Safe.t;  (** JSON array of {level,text,anchor,line} *)
}

type resolved = {
  path : string;
  ref : string;  (** agentos://knowledge/<kb>/pages/<path>[#anchor] *)
  exists : bool;
  anchor : string option;
  anchor_exists : bool option;
}

type link = {
  source_path : string;
  ordinal : int;  (** position among the page's links *)
  kind : Markdown.link_kind;
  raw : string;
  label : string option;
  target : string;
  target_knowledge_base : string option;
  target_path : string option;
  target_ref : string option;
  anchor : string option;
  line : int;
  context : string;
  resolved : resolved option;
  resolved_exists : bool;
  resolved_anchor_exists : bool;
}

type entrypoint = {
  path : string;
  title : string option;
  score : float;
  inbound_links : int;
  outbound_links : int;
  heading_count : int;
  unresolved_outbound_links : int;
}

(** Build documents for every page. [docs] is sorted by path. *)
val build_documents : page_input list -> doc list

(** Documents, links (resolved against the page set) and unresolved links.
    Backlinks are not stored: use [list_links_to]. *)
val build :
  knowledge_base:string ->
  page_input list ->
  (doc list * link list * link list)

(** [links] pointing at [target_path] in [knowledge_base] that resolved. *)
val list_links_to :
  knowledge_base:string -> target_path:string -> link list -> link list

(** Entrypoints of the page set: every page scored by inbound*5 +
    outbound*1.5 + min(headings,20) - unresolved*3, best first (ties: more
    inbound, more outbound, path). Callers take the top N. *)
val entrypoints : knowledge_base:string -> page_input list -> entrypoint list

(** The headings of one document as JSON. *)
val headings_json : heading list -> Yojson.Safe.t
