(** Deterministic, extractive summaries of session-memory turns.

    Pure: no model call, no I/O — a summary is a bounded reproducible function
    of the stored turn text. *)

type summary = {
  gist : string;
  request : string;
  response : string;
  words : string list;
}

val summarize : string -> summary
(** [summarize content] summarises a stored turn document
    ("## Request\\n\\n…\\n\\n## Response\\n\\n…"). *)

val summary_to_json : summary -> Yojson.Safe.t
