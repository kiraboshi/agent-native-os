(** The harness adapter interface (SPEC §3.1). One adapter per harness store;
    adapters decode a harness's native transcript into a raw event stream and
    the shared [Reducer] turns that stream into bounded, redacted turns.
    v1 harnesses: dsh, codex, pi, omp (owner ruling 2026-12-30). *)

type engine = Dsh | Codex | Pi | Omp

val engine_to_string : engine -> string
val engine_of_string : string -> engine option
val engines : engine list

type origin =
  | Interactive
  | Board
  | Routine
  | Fleet
  | Automated
  | Subagent

val origin_to_string : origin -> string
val is_automated_origin : origin -> bool

type header = {
  thread_id : string;
  parent_thread_id : string option;
  cwd : string option;
  started_at : string option;
  origin_hint : origin option;     (* from the harness header, when it says *)
  title : string option;
  excluded : string option;        (* e.g. codex "guardian_review": no turns *)
}

type event =
  | Turn_start of { at : string option }
  | Turn_end of { at : string option; final : string option }
  | User of { at : string option; text : string; injected : bool }
  | Assistant of {
      at : string option;
      text : string;
      model : string option;
      provider : string option;
      message_id : string option;   (* chunks of one message share an id *)
    }
  | Title of string
  | Model of { model : string option; provider : string option }
  | Header of header               (* first, once *)

type source = {
  key : string;                    (* "<engine>:<path>" *)
  mtime_ms : int64;
  size_bytes : int64;
  path : string;
}

type read_error =
  | Unreadable of string
  | Format_changed of string
  | Decode_failed of string
  | Too_large

val read_error_to_string : read_error -> string

type 'a result = ('a, read_error) Stdlib.result

(** Configured roots (from CLI/env), never hard-coded. *)
type env = {
  home : string;
  dsh_home : string;               (* $DSH_HOME | $HOME/.dsh *)
  codex_home : string;             (* $CODEX_HOME | $HOME/.codex *)
  pi_home : string;                (* $PI_HOME | $HOME/.pi *)
  omp_home : string;               (* $OMP_HOME | $HOME/.omp *)
  extra_roots : (engine * string) list;
}

val getenv_opt : string -> string option
val env_of_lookup : lookup:(string -> string option) -> env
val env_of_process : unit -> env
val roots_for : engine -> env -> string list

val source_key : engine -> string -> string
val engine_of_key : string -> engine option
val is_source_key_for : engine -> string -> bool

val max_record_bytes : int
(** 64 MiB: the largest transcript or JSON record an adapter reads (K35). *)

val jsonl_of_string : string -> Yojson.Safe.t Seq.t
(** Lines that are blank or not valid JSON (a torn tail line) are skipped. *)

val read_file_capped : string -> string result

val list_files :
  depth:int -> accept:(string -> bool) -> since:float -> max_files:int -> string ->
  (string * int64 * int64) list
(** [(path, mtime_ms, size_bytes)] of regular files under a directory (sorted),
    modified at or after [since]. *)

val list_sources :
  engine -> roots:string list -> since:float -> max_files:int -> depth:int ->
  accept:(string -> bool) -> unit -> source list

module type HARNESS = sig
  val engine : engine
  val format_version : string      (* bumped when the adapter's parse rules change *)
  val roots : env -> string list
  val list : env -> since:float -> max_files:int -> source list
  val header : source -> header option result
  val events : source -> event Seq.t result
end
