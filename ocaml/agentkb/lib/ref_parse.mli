(** Reference and handle grammar (spec §5.1–5.2). Pure.

    One parser for every reference form an agent may write:

    - short knowledge ref [kb:path[#anchor]] (split at the first [:]),
      [kb@remote:path];
    - transport URI [agentos://knowledge/<kb>/pages/<path>[#anchor]],
      with [decodex://] accepted as an input alias and [arboretum://]
      as a remote scheme;
    - memory turn URI [agentos://memory/<base>/threads/<id>/turn-<n>]
      ([decodex://memory/...] accepted, normalised to [agentos://]);
    - handle [thread:<id>[#turn-<n>]];
    - handle [kind:kind-id] for the knowledge kinds (plan, decision,
      evaluation, doc, method) and the record kinds (card, work,
      attempt, run, exception, pr), with optional [@revision];
    - requirement ids [FR-…] / [INV-…].

    Any form may carry a content pin [~sha256:<64 lower hex>] directly
    before its [#anchor] or at the end.

    [print] always emits the canonical transport URI with the
    [agentos://] scheme. *)

type scheme = Agentos | Decodex | Arboretum

type kind =
  | Plan
  | Decision
  | Evaluation
  | Doc
  | Method
  | Card
  | Work
  | Attempt
  | Run
  | Exception
  | Pr

type content_address = string  (** ["sha256:" ^ 64 lowercase hex] *)

type knowledge = {
  scheme : scheme;
  knowledge_base : string;
  remote : string option;
  path : string;
  anchor : string option;
  content : content_address option;
}

type memory_turn = {
  base : string;
  thread_id : string;
  turn : int;
  content : content_address option;
}

type thread_ref = {
  thread_id : string;
  turn : int option;
  content : content_address option;
}

type req_kind = Fr | Inv

type requirement = { req_kind : req_kind; req_id : string }

type t =
  | Handle of kind * string * string option * string option * content_address option
      (** kind, kind-id, revision, anchor, content pin *)
  | Requirement of requirement
  | Ref of knowledge
  | Memory_turn of memory_turn
  | Thread of thread_ref

val kind_of_string : string -> kind option
val string_of_kind : kind -> string
val string_of_scheme : scheme -> string

(** Parse any reference form. Whitespace around the input is ignored. *)
val parse : string -> (t, Err.t) result

(** Canonical transport URI ([agentos://…]) with the content pin before
    the anchor. *)
val print : t -> string

(** Bare content hash ([sha256:<hex>] without the ["sha256:"] prefix). *)
val address_of_hash : string -> content_address option

(** "sha256:" + 64 lowercase hex. *)
val is_content_address : string -> bool

(** Normalise a page path: trim surrounding slashes, reject backslashes,
    empty, [.] and [..] segments, and absolute paths. *)
val normalize_path : string -> (string, Err.t) result

(** Parse ["sha256:<64 lower hex>"]. *)
val parse_content_address : string -> (content_address, Err.t) result

(** Split a pin ["~sha256:<hex>"] that sits directly before [#] or at the
    end of [s]; returns the string without the pin and the pin. *)
val split_content_pin : string -> string * content_address option

(** Percent-encoding for one URI path segment (RFC 3986 unreserved set
    kept; UTF-8 bytes encoded). *)
val encode_segment : string -> string

(** Decode percent escapes; invalid escapes are kept literally. *)
val decode_segment : string -> string

(** Split a content-addressable ref into (without pin, pin). *)
val without_content_address : string -> string * content_address option

(** Re-attach a pin to a ref, before any [#anchor]. *)
val with_content_address : string -> content_address option -> string
