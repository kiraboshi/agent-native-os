(** Git source for a library base (SPEC §3.2, K6–K10). The repository is
    never written. Git runs as a blocking subprocess with a timeout and an
    output cap; call it from any domain (no Eio context needed). *)

type limits = {
  max_files : int;        (* pages *)
  max_file_bytes : int;   (* per page *)
  max_total_bytes : int;  (* per snapshot *)
  timeout_ms : int;       (* per Git call *)
  max_tree_bytes : int;   (* cap on the ls-tree listing output *)
}

val default_limits : limits
(** 5,000 pages, 2 MiB per page, 64 MiB per snapshot, 30 s per call. *)

type file = {
  path : string;          (* relative to the base's path *)
  content : string;
  content_hash : string;  (* bare sha256 hex of the blob bytes *)
  size_bytes : int;
  git_object : string;    (* blob id *)
}

type skipped = { path : string; reason : string }

type snapshot = {
  revision : string;      (* the resolved commit id *)
  files : file list;
  skipped : skipped list;
  complete : bool;        (* false when a bound truncated the listing: do not delete *)
}

type run_result = { code : int; stdout : string; stderr : string }

type runner =
  root:string -> args:string list -> input:string option -> timeout_ms:int -> max_bytes:int -> run_result

val run_git : runner

val resolve_revision : ?limits:limits -> ?run:runner -> root:string -> string -> (string, Err.t) result
(** [resolve_revision ~root ref] → the commit id ([rev-parse --verify <ref>^{commit}]). *)

val default_ref : ?limits:limits -> ?run:runner -> root:string -> unit -> string
(** The default branch rule (K8): ["origin/HEAD"] when that ref exists
    locally, else ["HEAD"]. *)

val resolve_ref : ?limits:limits -> ?run:runner -> root:string -> string option -> (string * string, Err.t) result
(** [resolve_ref ~root (Some ref | None)] → (ref name used, commit id). *)

val current_revision : ?limits:limits -> ?run:runner -> root:string -> string option -> string option
(** Freshness check (K9): the commit id [ref] (default rule when [None])
    resolves to, one Git call, or [None] when it does not resolve. *)

val read_snapshot :
  ?limits:limits -> ?run:runner -> root:string -> revision:string -> string -> (snapshot, Err.t) result
(** [read_snapshot ~root ~revision path]: [ls-tree] + [cat-file --batch] at a
    commit id; only [.md]/[.markdown] files (case-insensitive) under [path];
    symlinks and oversized pages are skipped by name; [complete = false] when
    a bound truncated the listing. *)

val snapshot :
  ?limits:limits -> ?run:runner -> root:string -> ?ref_:string -> path:string -> unit ->
  (snapshot, Err.t) result
(** [snapshot ~root ?ref_ ~path ()]: resolve the ref ([default_ref] when
    [ref_] is [None]) and read the Markdown pages at that commit; three Git
    calls in total. *)
