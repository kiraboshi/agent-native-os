(** The memory source driver (SPEC §3.1, §3.4, §3.6, §3.7; K34–K37): one
    shared driver over the harness adapters. Per harness with an existing
    root: list candidate transcripts modified at or after [since]; compare
    the change key (engine, format_version, mtime_ms, size_bytes) with the
    store's [memory_file] row; read the header; map the cwd to a project
    (longest registered root; a worktree maps to its project); read events
    and reduce them into bounded, redacted turns; write the turns into the
    memory base's active generation and record the file state. *)

module H = Harness_sig

type t = {
  key : string;                      (* source key: "<engine>:<path>" *)
  engine : H.engine;
  format_version : string;
  mtime_ms : int64;
  size_bytes : int64;
  path : string;
  header : H.header;
  project : Store_sig.project option; (* None: the central sessions base *)
  base : Store_sig.base;
  generation : int;                  (* the base's active generation *)
  origin : H.origin;
  turns : Store_sig.turn_doc list;
}

type item_status = { sk_key : string; sk_status : string }

type sync_result = {
  candidates : int;                  (* transcripts listed *)
  changed : int;                     (* change key differs from the recorded state *)
  parsed : int;                      (* changed transcripts parsed in this pass (<= max_files) *)
  remaining : int;                   (* changed transcripts left for the next pass *)
  failed : int;                      (* header/events read failed (recorded "failed") *)
  unmapped : int;                    (* cwd mapped to no project (recorded "unmapped") *)
  written : t list;                  (* applied by [apply] / [sync_memory] *)
  skipped : item_status list;        (* "unmapped" | "excluded" | "invalid" | "failed" *)
}

type config = {
  env : H.env;                       (* roots (DSH_HOME, CODEX_HOME, PI_HOME, OMP_HOME, extra_roots) *)
  harnesses : (module H.HARNESS) list;
  since : float;                     (* retention cutoff, epoch seconds; 0. = keep all *)
  max_files : int;                   (* changed transcripts parsed per pass (1,500) *)
  limits : Reducer.limits;
  automated_roots : string list;     (* AGENTKB_AUTOMATED_ROOTS, colon-separated *)
  sessions_base : string;            (* AGENTKB_SESSIONS_BASE, default "sessions" *)
  sessions_owner : string option;    (* AGENTKB_SESSIONS_OWNER, default human:<$USER> *)
  now : float;
}

val default_max_files : int
val harness_module : H.engine -> (module H.HARNESS)
val all_harnesses : unit -> (module H.HARNESS) list
val env_of_process : unit -> H.env
val automated_roots_of_env : unit -> string list
val sessions_base_of_env : unit -> string
val sessions_owner_of_env : unit -> string option
(** The central sessions base name: [AGENTKB_SESSIONS_BASE] or "sessions". *)

val config_of_env :
  ?env:H.env -> ?since:float -> ?max_files:int -> unit -> config
(** Defaults: all four v1 harnesses, [since = 0.] (permanent retention),
    1,500 files, [AGENTKB_AUTOMATED_ROOTS], now. *)

val project_for_cwd : Store_sig.project list -> string -> Store_sig.project option
val project_for_worktree : Store_sig.project list -> string -> Store_sig.project option
(** Longest registered root that is a prefix of the cwd. *)

val git_common_dir_of_cwd : string -> string option
(** The git common dir of the checkout containing a cwd (a worktree's common
    dir equals its project's). *)

val is_automated_cwd : string list -> string -> bool
val origin_of : automated_roots:string list -> H.header -> H.origin

module For (S : Store_sig.S) : sig
  val plan : S.t -> config:config -> Store_sig.project list -> (sync_result, Err.t) result
  (** The work list (list, compare, header, map, reduce). The only store
      writes are the file-state rows of skipped/failed files. *)

  val apply_item : S.t -> t -> (unit, Err.t) result
  (** Replace the thread's turns in the base's active generation (its old
      rows are deleted first) and record the file state ("indexed" | "empty"). *)

  val apply : S.t -> sync_result -> (sync_result, Err.t) result

  val sync_memory : S.t -> projects:Store_sig.project list -> config:config ->
    (sync_result, Err.t) result
  (** One pass: plan, then apply. *)
end
