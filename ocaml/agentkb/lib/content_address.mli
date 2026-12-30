(** Content addresses (spec §5.3, K17–K20).

    A content address is ["sha256:<64 lowercase hex>"] over a citable unit's
    canonical bytes: a page, a section (heading to the next heading of the
    same or higher level, skipping fenced code), a memory turn, or a library
    snapshot ([library_root], the hash of the sorted [path<TAB>address\n]
    lines). *)

type t = string  (** ["sha256:" ^ 64 lowercase hex] *)

(** Address of [bytes]: ["sha256:" ^ sha256_hex bytes]. *)
val of_bytes : string -> t

(** Bare 64-hex digest of [bytes] (the store's [content_hash] column). *)
val digest_bytes : string -> string

(** [Some ("sha256:" ^ hex)] when [hex] is a bare 64 lowercase hex digest. *)
val address_of_hash : string -> t option

(** The bare hex digest of an address, or [None] if malformed. *)
val hex_of_address : string -> string option

val is_valid : string -> bool

(** ["<ref>~sha256:<hex>[#fragment]"] — the pin goes before the anchor. *)
val with_content_address : string -> t option -> string

(** Split a ref's ["~sha256:<hex>"] pin off (before [#] or at the end). *)
val without_content_address : string -> string * t option

type section = {
  anchor : string;
  level : int;
  start_pos : int;  (** byte offset of the heading line *)
  end_pos : int;    (** byte offset where the next same-or-higher heading starts *)
}

(** Heading sections in order, skipping fenced code. Duplicate anchors get
    [-1], [-2], … *)
val markdown_sections : string -> section list

(** Bytes of the section with [anchor], or [None] when no heading has it. *)
val section_content : string -> string -> string option

(** Address of the section [anchor] in [content]. *)
val section_address : string -> string -> t option

(** Address of every section, by anchor, in order. *)
val section_addresses : string -> (string * t) list

(** Merkle root of a library snapshot: sha256 of the sorted
    [path\taddress\n] lines. Order-independent. *)
val library_root : (string * t) list -> t

(** The Decodex wording for a pinned read whose content changed:
    ["superseded: <ref> now holds other content (cited ~<cited>; current is ~<current>). Read the current version or the cited one from history."]
    or, when the cited content is no longer available,
    ["unavailable: <ref> no longer has the cited content ~<cited>."]. *)
val superseded_message : string -> t -> t option -> string
