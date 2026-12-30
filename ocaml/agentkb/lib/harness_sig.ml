(** The harness adapter interface (SPEC §3.1). One adapter per harness store;
    adapters decode a harness's native transcript into a raw event stream,
    the shared [Reducer] turns that stream into bounded, redacted turns.

    v1 harnesses: dsh, codex, pi, omp (owner ruling 2026-12-30). *)

type engine = Dsh | Codex | Pi | Omp

let engine_to_string = function
  | Dsh -> "dsh"
  | Codex -> "codex"
  | Pi -> "pi"
  | Omp -> "omp"

let engine_of_string = function
  | "dsh" -> Some Dsh
  | "codex" -> Some Codex
  | "pi" -> Some Pi
  | "omp" -> Some Omp
  | _ -> None

let engines = [ Dsh; Codex; Pi; Omp ]

type origin =
  | Interactive
  | Board
  | Routine
  | Fleet
  | Automated
  | Subagent

let origin_to_string = function
  | Interactive -> "interactive"
  | Board -> "board"
  | Routine -> "routine"
  | Fleet -> "fleet"
  | Automated -> "automated"
  | Subagent -> "subagent"

let is_automated_origin = function
  | Interactive -> false
  | Board | Routine | Fleet | Automated | Subagent -> true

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
      message_id : string option;   (* id lets chunks of one message join *)
    }
  | Title of string
  | Model of { model : string option; provider : string option }
  | Header of header               (* first, once *)

type source = {
  key : string;                    (* stable identity: "<engine>:<path>" *)
  mtime_ms : int64;
  size_bytes : int64;
  path : string;
}

type read_error =
  | Unreadable of string
  | Format_changed of string
  | Decode_failed of string
  | Too_large

let read_error_to_string = function
  | Unreadable m -> "unreadable: " ^ m
  | Format_changed m -> "format changed: " ^ m
  | Decode_failed m -> "decode failed: " ^ m
  | Too_large -> "too large"

type 'a result = ('a, read_error) Stdlib.result

(** Configured roots (env/CLI), never hard-coded. *)
type env = {
  home : string;
  dsh_home : string;
  codex_home : string;
  pi_home : string;                (* $PI_HOME | $HOME/.pi *)
  omp_home : string;               (* $OMP_HOME | $HOME/.omp *)
  extra_roots : (engine * string) list;  (* per-cell or test stores *)
}

let getenv_opt k = try Some (Sys.getenv k) with Not_found -> None

let env_of_lookup ~lookup =
  let home = Option.value (lookup "HOME") ~default:"/nonexistent" in
  let pick var default = match lookup var with Some v when v <> "" -> v | _ -> default in
  {
    home;
    dsh_home = pick "DSH_HOME" (Filename.concat home ".dsh");
    codex_home = pick "CODEX_HOME" (Filename.concat home ".codex");
    pi_home = pick "PI_HOME" (Filename.concat home ".pi");
    omp_home = pick "OMP_HOME" (Filename.concat home ".omp");
    extra_roots = [];
  }

let env_of_process () = env_of_lookup ~lookup:getenv_opt

(** The source keys an adapter emits for [path]: ["<engine>:<path>"]. *)
let source_key (e : engine) (path : string) : string =
  engine_to_string e ^ ":" ^ path

(** Which [engine] a memory file row belongs to, from its source key. *)
let engine_of_key (key : string) : engine option =
  match String.index_opt key ':' with
  | None -> None
  | Some i -> engine_of_string (String.sub key 0 i)

let is_source_key_for (e : engine) (key : string) : bool =
  match engine_of_key key with Some x -> x = e | None -> false

(** The maximum transcript size an adapter reads (K35: 64 MiB per record). *)
let max_record_bytes = 64 * 1024 * 1024

(** A line-oriented JSONL reader shared by the text adapters. Lines that are
    not valid JSON (a torn tail line from a crash mid-append) are skipped,
    never fatal. *)
let jsonl_of_string (s : string) : Yojson.Safe.t Seq.t =
  let lines = String.split_on_char '\n' s in
  let parsed =
    List.filter_map
      (fun line ->
        let t = String.trim line in
        if t = "" then None
        else
          match Json.of_string t with
          | Ok j -> Some j
          | Error _ -> None)
      lines
  in
  List.to_seq parsed

let read_file_capped (path : string) : string result =
  match (try Ok (Unix.stat path) with Unix.Unix_error (e, _, _) -> Error e) with
  | Error e -> Error (Unreadable (Unix.error_message e))
  | Ok st ->
      if st.Unix.st_size > max_record_bytes then Error Too_large
      else (
        match (try Ok (open_in_bin path) with Sys_error m -> Error m) with
        | Error m -> Error (Unreadable m)
        | Ok ic ->
            Fun.protect
              ~finally:(fun () -> close_in_noerr ic)
              (fun () ->
                match (try Ok (really_input_string ic st.Unix.st_size) with End_of_file -> Error "short read") with
                | Ok s -> Ok s
                | Error m -> Error (Unreadable m)))

(** The list of root directories an adapter reads for its engine. *)
let roots_for (e : engine) (env : env) : string list =
  let own =
    match e with
    | Dsh -> [ env.dsh_home ]
    | Codex -> [ env.codex_home ]
    | Pi -> [ env.pi_home ]
    | Omp -> [ env.omp_home ]
  in
  own @ List.filter_map (fun (e', r) -> if e' = e then Some r else None) env.extra_roots

(** List files under [dir] (up to [depth] directory levels below it, sorted by
    path) whose name matches [accept] and whose mtime is at or after [since],
    stopping at [max_files]. Missing or unreadable directories list nothing. *)
let list_files ~depth ~accept ~since ~max_files (dir : string) : (string * int64 * int64) list =
  let out = ref [] in
  let count = ref 0 in
  let rec walk d level =
    if !count >= max_files then ()
    else
      match (try Ok (Sys.readdir d) with Sys_error _ -> Error ()) with
      | Error () -> ()
      | Ok entries ->
          Array.sort String.compare entries;
          Array.iter
            (fun name ->
              if !count < max_files then
                let p = Filename.concat d name in
                match (try Some (Unix.lstat p) with Unix.Unix_error _ -> None) with
                | None -> ()
                | Some st -> (
                    match st.Unix.st_kind with
                    | Unix.S_DIR -> if level < depth then walk p (level + 1)
                    | Unix.S_REG ->
                        let mtime_ms = Int64.of_float (st.Unix.st_mtime *. 1000.) in
                        if accept name && mtime_ms >= Int64.of_float since then (
                          incr count;
                          out := (p, mtime_ms, Int64.of_int st.Unix.st_size) :: !out)
                    | _ -> ()))
            entries
  in
  walk dir 0;
  List.rev !out

(** Collect sources across [roots] of one engine, bounded by [max_files]. *)
let list_sources (e : engine) ~roots ~since ~max_files ~depth ~accept () : source list =
  let out = ref [] in
  List.iter
    (fun root ->
      let remaining = max_files - List.length !out in
      if remaining > 0 then
        List.iter
          (fun (p, mtime_ms, size_bytes) ->
            out := { key = source_key e p; mtime_ms; size_bytes; path = p } :: !out)
          (list_files ~depth ~accept ~since ~max_files:remaining root))
    roots;
  List.rev !out

(** The adapter contract. *)
module type HARNESS = sig
  val engine : engine
  val format_version : string      (* bumped when the adapter's parse rules change *)
  val roots : env -> string list
  val list : env -> since:float -> max_files:int -> source list
  val header : source -> header option result
  val events : source -> event Seq.t result
end
