(** Shared deterministic turn reducer (SPEC §3.1, §3.1.1, K34, K35). *)

module S = Harness_sig

type limits = {
  request_bytes : int;
  response_bytes : int;
  turns_per_thread : int;
}

val default_limits : limits
(** Request 6 KiB, response 10 KiB, 400 turns per thread. *)

(** Redaction seam. Wire [Agentkb.Redact.redact] (signature
    [string -> string * (string * int) list]) before running a sync. *)
val set_redactor : (string -> string * (string * int) list) -> unit
val redact : string -> string * (string * int) list

val bound : string -> int -> string
(** Cut to [max] bytes at a UTF-8 boundary, followed by
    ["\n…[truncated N bytes]"]. *)

val fit_response : string -> string -> int -> string
(** [fit_response commentary final max]: the final report is kept whole (up to
    [max]); commentary is cut first, keeping whatever room remains above 256
    bytes. *)

val title_of_request : string -> string
(** First non-empty request line, cut to 120 characters. *)

type turn = {
  thread_id : string;
  engine : S.engine;
  index : int;                       (* 1-based, after slicing *)
  request : string;                  (* redacted, bounded *)
  response : string;                 (* redacted, bounded *)
  started_at : string option;
  completed_at : string option;
  model : string option;
  provider : string option;
  cwd : string option;
  origin : S.origin;
  parent_thread_id : string option;
  title : string;                    (* first request line, <= 120 chars *)
  header_title : string option;      (* last Title event of the thread *)
  redactions : (string * int) list;  (* per-kind counts, K34 *)
  transcript : string;               (* source key *)
}

val turn_doc : ?project:string option -> transcript:string -> turn -> Store_sig.turn_doc
(** Document ["## Request\n\n…\n\n## Response\n\n…\n"] at
    [threads/<threadId>/turn-<n>]; [content_hash] is
    ["sha256:<hex>"] of the content; metadata carries threadId, index,
    engine, origin, model, provider, cwd, project, startedAt, completedAt,
    redactions, parentThreadId, title, headerTitle, transcript. [project] is
    the project slug when the session's cwd mapped to a registered project
    (null otherwise); it is a filter dimension, not a base selector. *)

val reduce :
  engine:S.engine -> origin:S.origin -> transcript:string ->
  ?limits:limits -> S.event Seq.t -> turn list
(** A human [User] opens a turn; [Turn_start]/[Turn_end] bracket turns where
    the harness has them (a bracket with no human message is dropped); a
    [Turn_end] final report overrides the last assistant text; [Assistant]
    text joins the open turn (chunks sharing a [message_id] concatenate); a
    turn with an empty request is dropped; the [turns_per_thread] most recent
    turns are kept and re-indexed from 1. Automated origins keep the request
    and the final report only. *)

val turn_docs :
  engine:S.engine -> origin:S.origin -> transcript:string ->
  ?project:string option ->
  ?limits:limits -> S.event Seq.t -> Store_sig.turn_doc list
