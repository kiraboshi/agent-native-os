(** OKF concepts and frontmatter edges (spec K21). Pure.

    A page becomes a concept when it is not [index.md]/[log.md], ends in
    [.md], starts with YAML frontmatter delimited by [---] lines, and the
    frontmatter has a non-empty string [type].

    The frontmatter parser supports a YAML subset: top-level and nested
    block maps by indentation, block lists ([- item]), inline lists
    ([[a, "b"]]), plain/single/double quoted scalars, booleans, integers,
    null (~, null, empty). Flow maps and anchors are not supported. *)

type edge_type =
  | Markdown_link
  | Citation
  | Derived_from
  | Promoted_from
  | Supersedes
  | Depends_on
  | Relaxes
  | Library_link

val string_of_edge_type : edge_type -> string

type edge = {
  edge_type : edge_type;
  target_concept_id : string option;
  target_path : string option;
  target_resource : string option;
  label : string option;
  metadata : Yojson.Safe.t;
}

type concept = {
  concept_id : string;
  path : string;
  type_ : string;
  title : string;
  description : string option;
  resource : string option;
  tags : string list;
  frontmatter : Yojson.Safe.t;
  body : string;
  edges : edge list;
}

type issue = {
  code : string;
  message : string;
}

type parse_result = {
  is_concept_path : bool;
  concept : concept option;
  issues : issue list;
}

(** Parse a page as an OKF concept. *)
val parse : path:string -> content:string -> parse_result

(** Concept id from a path: the path without [.md]. *)
val concept_id_of_path : string -> string

(** [true] when the path may hold a concept (ends in .md, not index.md/log.md). *)
val is_concept_path : string -> bool

(** Parse the YAML subset used by OKF frontmatter into JSON. *)
val parse_yaml : string -> (Yojson.Safe.t, string) result

(** Split frontmatter and body: [(Some frontmatter, body)] or [(None, content)]. *)
val split_frontmatter : string -> (Yojson.Safe.t * string) option

(** Glossary terms from a terminology page: bold terms opening a table row
    or list item, at most 400, deduplicated in order. *)
val glossary_terms : string -> string list

(** Title derived from a concept id when frontmatter has none. *)
val title_from_concept_id : string -> string
