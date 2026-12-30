(** Markdown structure: headings with GitHub-style anchors and links
    (cmarkit CommonMark parse). Pure.

    Anchors: lowercase, strip non-[a-z0-9 _-] characters, whitespace runs to
    a single '-', dashes collapsed, trimmed; duplicate anchors in one document
    get [-1], [-2], … *)

type heading = {
  level : int;
  text : string;   (** heading text with inline markup removed *)
  anchor : string;
  line : int;      (** 1-based line number of the heading *)
}

(** Headings of a document, in order. *)
val headings : string -> heading list

(** GitHub-style anchor for a heading text, without dedupe. *)
val anchor_of_text : string -> string

(** Plain text of a Markdown string (code spans kept, markup dropped). *)
val plain_text : string -> string

(** Word count: runs of [A-Za-z0-9_] outside code. *)
val word_count : string -> int

type link_kind = Internal_page | Same_page_anchor | File_resource | External | Cross_kb

val string_of_kind : link_kind -> string

type link = {
  raw : string;            (** the raw link source, e.g. [text](target) *)
  label : string;
  target : string;         (** link destination *)
  line : int;              (** 1-based line of the link *)
  context : string;        (** the trimmed source line, cut to 200 chars *)
  kind : link_kind;
}

(** Links in document order: inline, reference (resolved through the
    document's definitions), autolinks. Images and code are skipped. *)
val links : string -> link list

(** Context line cut to at most [n] characters. *)
val truncate_context : int -> string -> string
