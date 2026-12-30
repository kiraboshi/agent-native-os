(** The memory source driver (SPEC §3.1, §3.4, §3.6, §3.7; K34–K37): the one
    shared driver over the harness adapters. Per harness with an existing
    root: list candidate transcripts modified at or after [since]; stat and
    compare the change key (engine, format_version, mtime_ms, size_bytes)
    with the store's [memory_file] row; read the header; map the cwd to a
    project (longest registered root; a worktree maps to its project); read
    the events and reduce them into bounded, redacted turns; write the turns
    into the memory base's active generation and record the file state.

    Origin (R11): the header's [origin_hint], a cwd under an automated root
    ([env.automated_roots] from [AGENTKB_AUTOMATED_ROOTS]), or else
    interactive. A thread is automated when any of those holds. A subagent
    whose parent is in the same pass inherits the parent's origin when the
    parent is automated. *)

module H = Harness_sig

type t = {
  key : string;                      (* source key: "<engine>:<path>" *)
  engine : H.engine;
  format_version : string;
  mtime_ms : int64;
  size_bytes : int64;
  path : string;
  header : H.header;
  project : Store_sig.project option;   (* None: the central sessions base *)
  base : Store_sig.base;
  generation : int;
  origin : H.origin;
  turns : Store_sig.turn_doc list;
}


type item_status = { sk_key : string; sk_status : string }

type sync_result = {
  candidates : int;
  changed : int;
  parsed : int;
  remaining : int;
  failed : int;
  unmapped : int;
  written : t list;
  skipped : item_status list;   (* "unmapped" | "excluded" | "invalid" | "failed" *)
}

type config = {
  env : H.env;
  harnesses : (module H.HARNESS) list;
  since : float;                     (* retention cutoff (epoch seconds); keep retention = 0. *)
  max_files : int;                   (* changed transcripts parsed per pass (1,500) *)
  limits : Reducer.limits;
  automated_roots : string list;     (* AGENTKB_AUTOMATED_ROOTS, colon-separated *)
  sessions_base : string;            (* AGENTKB_SESSIONS_BASE, default "sessions" *)
  sessions_owner : string option;    (* AGENTKB_SESSIONS_OWNER, default human:<$USER> *)
  now : float;
}

let default_max_files = 1500

let harness_module = function
  | H.Dsh -> (module Harness_dsh : H.HARNESS)
  | H.Codex -> (module Harness_codex : H.HARNESS)
  | H.Pi -> (module Harness_pi : H.HARNESS)
  | H.Omp -> (module Harness_omp : H.HARNESS)

let all_harnesses () = List.map harness_module H.engines

let env_of_process () = H.env_of_process ()

let automated_roots_of_env () =
  match H.getenv_opt "AGENTKB_AUTOMATED_ROOTS" with
  | None -> []
  | Some s ->
      String.split_on_char ':' s
      |> List.map String.trim
      |> List.filter (fun p -> p <> "")

let sessions_base_of_env () =
  match H.getenv_opt "AGENTKB_SESSIONS_BASE" with
  | Some s when String.trim s <> "" -> String.trim s
  | _ -> "sessions"

let sessions_owner_of_env () =
  match H.getenv_opt "AGENTKB_SESSIONS_OWNER" with
  | Some s when String.trim s <> "" -> Some (String.trim s)
  | _ -> (
      match H.getenv_opt "USER" with
      | Some u when String.trim u <> "" -> Some ("human:" ^ String.trim u)
      | _ -> None)

let config_of_env ?(env = env_of_process ()) ?(since = 0.) ?(max_files = default_max_files) () =
  {
    env;
    harnesses = all_harnesses ();
    since;
    max_files;
    limits = Reducer.default_limits;
    automated_roots = automated_roots_of_env ();
    sessions_base = sessions_base_of_env ();
    sessions_owner = sessions_owner_of_env ();
    now = Unix.gettimeofday ();
  }

(* ---- cwd → project ---- *)

let normalize (p : string) : string =
  let rec collapse s =
    match Str.search_forward (Str.regexp "/\\./") s 0 with
    | i -> collapse (String.sub s 0 i ^ "/" ^ String.sub s (i + 3) (String.length s - i - 3))
    | exception Not_found -> s
  in
  let s = collapse p in
  let s = if String.length s > 1 && s.[String.length s - 1] = '/' then String.sub s 0 (String.length s - 1) else s in
  s

let is_under ~root path =
  root = "/"
  || path = root
  || (String.length path > String.length root
      && String.sub path 0 (String.length root) = root
      && path.[String.length root] = '/')

(** The project whose registered root is the longest prefix of [cwd]. *)
let project_for_cwd (projects : Store_sig.project list) (cwd : string) : Store_sig.project option =
  if cwd = "" then None
  else
    let cwd = normalize cwd in
    List.fold_left
      (fun best (p : Store_sig.project) ->
        if p.removed_at <> None then best
        else
          let root = normalize p.root_path in
          if is_under ~root cwd then
            match best with
            | None -> Some (p, String.length root)
            | Some (_, l) -> if String.length root > l then Some (p, String.length root) else best
          else best)
      None projects
    |> Option.map fst

(* A worktree's git dir is <repo>/.git/worktrees/<name>; its common dir is the
   project's git dir. *)
let git_common_dir_of_cwd (cwd : string) : string option =
  let rec walk dir depth =
    if depth < 0 then None
    else
      let dotgit = Filename.concat dir ".git" in
      match (try Some (Unix.lstat dotgit) with Unix.Unix_error _ -> None) with
      | Some st -> (
          match st.Unix.st_kind with
          | Unix.S_DIR -> Some (normalize dotgit)
          | Unix.S_REG -> (
              match (try Ok (let ic = open_in dotgit in let s = input_line ic in close_in ic; s) with End_of_file | Sys_error _ -> Error ()) with
              | Ok line when String.length line > 8 && String.sub line 0 8 = "gitdir: " ->
                  let gd = String.trim (String.sub line 8 (String.length line - 8)) in
                  let gd = if gd <> "" && gd.[0] = '/' then gd else Filename.concat dir gd in
                  let gd = normalize gd in
                  let suffix = "/.git/worktrees/" in
                  (match
                     let n = String.length gd and m = String.length suffix in
                     let rec find i = if i + m > n then None else if String.sub gd i m = suffix then Some i else find (i + 1) in
                     find 0
                   with
                  | Some i -> Some (String.sub gd 0 i ^ "/.git")
                  | None -> Some gd)
              | _ -> None)
          | _ -> None)
      | None ->
          let parent = Filename.dirname dir in
          if parent = dir then None else walk parent (depth - 1)
  in
  walk (normalize cwd) 8

(** §3.6/§2.4: a cwd inside a worktree of a registered repository maps to
    that project even when it is not under the project's root path (the
    worktree lives elsewhere, e.g. `.agents/worktrees/<name>`). The walk in
    [git_common_dir_of_cwd] normalises a worktree's [.git] file to the main
    checkout's `.git`; a project's [git_common_dir] is compared by resolved
    path. When several projects match (impossible for one common dir), the
    longest root wins. *)
let project_for_worktree (projects : Store_sig.project list) (cwd : string) :
    Store_sig.project option =
  match git_common_dir_of_cwd cwd with
  | None -> None
  | Some common ->
      let common =
        match (try Some (Unix.realpath common) with Unix.Unix_error _ -> None) with
        | Some r -> normalize r
        | None -> common
      in
      List.fold_left
        (fun best (p : Store_sig.project) ->
          if p.removed_at <> None then best
          else
            match p.Store_sig.git_common_dir with
            | None -> best
            | Some g ->
                let g =
                  match (try Some (Unix.realpath g) with Unix.Unix_error _ -> None) with
                  | Some r -> normalize r
                  | None -> normalize g
                in
                if g = common then
                  match best with
                  | None -> Some (p, String.length (normalize p.root_path))
                  | Some (_, l) ->
                      if String.length (normalize p.root_path) > l then
                        Some (p, String.length (normalize p.root_path))
                      else best
                else best)
        None projects
      |> Option.map fst

let is_automated_cwd (roots : string list) (cwd : string) : bool =
  let cwd = normalize cwd in
  List.exists (fun r -> is_under ~root:(normalize r) cwd) roots

let origin_of ~automated_roots (header : H.header) : H.origin =
  match header.origin_hint with
  | Some o -> o
  | None -> (
      match header.cwd with
      | Some cwd when is_automated_cwd automated_roots cwd -> H.Automated
      | _ -> H.Interactive)

(* ---- store helpers and the driver (functor over the store) ---- *)

module For (S : Store_sig.S) = struct
  (** The central sessions base (every transcript, project is a metadata
      dimension): a memory base with [project_id = None] named [config.sessions_base]. *)
  let sessions_base (store : S.t) (name : string) : Store_sig.base option =
    match S.get_base store name with
    | Ok b when b.Store_sig.source_mode = "session" && b.Store_sig.active_generation <> None -> Some b
    | Ok _ -> None
    | Error (e : Err.t) -> if e.Err.code = Err.Unknown_base then None else None

  let open_bases (store : S.t) (projects : Store_sig.project list) :
      ((string, Store_sig.project * Store_sig.base) Hashtbl.t, Err.t) result =
    let tbl = Hashtbl.create 8 in
    let rec loop = function
      | [] -> Ok tbl
      | (p : Store_sig.project) :: rest -> (
          if p.Store_sig.removed_at <> None then loop rest
          else
            let name = Ids.memory_base_name p.Store_sig.slug in
            match S.get_base store name with
            | Ok b when b.Store_sig.active_generation <> None -> Hashtbl.replace tbl name (p, b); loop rest
            | Ok _ -> loop rest
            | Error (e : Err.t) ->
                if e.Err.code = Err.Unknown_base then loop rest else Error e)
    in
    loop projects

  let changed ?(central = false) (prev : Store_sig.memory_file option) (engine : H.engine) (fv : string) (src : H.source) =
    match prev with
    | None -> true
    | Some m ->
        (* A file recorded "unmapped" had no base to go to; once a central
           sessions base exists it must be re-parsed and indexed. *)
        (central && m.Store_sig.status = "unmapped")
        || not
             (m.Store_sig.engine = H.engine_to_string engine
             && m.Store_sig.format_version = fv
             && m.Store_sig.mtime_ms = src.H.mtime_ms
             && m.Store_sig.size_bytes = src.H.size_bytes)

  let file_row ~engine ~fv (src : H.source) ~status ~thread_id ~base_id ~turns =
    {
      Store_sig.path = src.H.key;
      engine = H.engine_to_string engine;
      format_version = fv;
      mtime_ms = src.H.mtime_ms;
      size_bytes = src.H.size_bytes;
      thread_id;
      base_id;
      turn_count = turns;
      status;
    }

  let put_state (store : S.t) ~engine ~fv (src : H.source) ~status ~thread_id ~base_id ~turns =
    S.put_memory_file store (file_row ~engine ~fv src ~status ~thread_id ~base_id ~turns)

  (** The work list: list, compare, read, map, reduce. The only store writes
      are the file-state rows of files that are skipped or failed (recorded
      here so the next pass does not re-parse them). *)
  let plan (store : S.t) ~(config : config) (projects : Store_sig.project list) :
      (sync_result, Err.t) result =
    let cfg = config in
    match open_bases store projects with
    | Error e -> Error e
    | Ok bases ->
        let central = sessions_base store cfg.sessions_base in
        let written = ref [] in
        let skipped = ref [] in
        let candidates_n = ref 0 and changed_n = ref 0 and parsed_n = ref 0 in
        let remaining_n = ref 0 and failed_n = ref 0 and unmapped_n = ref 0 in
        let failure : Err.t option ref = ref None in
        let fail e = if !failure = None then failure := Some e in
        let origins : (string, H.origin) Hashtbl.t = Hashtbl.create 16 in
        let record_skip ~engine ~fv src status =
          if status = "unmapped" then incr unmapped_n;
          if status = "failed" then incr failed_n;
          skipped := { sk_key = src.H.key; sk_status = status } :: !skipped;
          match put_state store ~engine ~fv src ~status ~thread_id:None ~base_id:None ~turns:0 with
          | Ok () -> ()
          | Error e -> fail e
        in
        List.iter
          (fun (module A : H.HARNESS) ->
            if !failure = None then
              let engine = A.engine in
              let fv = A.format_version in
              let sources = A.list cfg.env ~since:cfg.since ~max_files:(max 1 cfg.max_files * 4) in
              List.iter
                (fun (src : H.source) ->
                  if !failure = None then (
                    incr candidates_n;
                    match S.get_memory_file store ~path:src.H.key with
                    | Error e -> fail e
                    | Ok prev ->
                        if changed ~central:(central <> None) prev engine fv src then (
                          incr changed_n;
                          if !parsed_n >= max 1 cfg.max_files then incr remaining_n
                          else (
                            incr parsed_n;
                            match A.header src with
                            | Error _ -> record_skip ~engine ~fv src "failed"
                            | Ok None -> record_skip ~engine ~fv src "invalid"
                            | Ok (Some h) ->
                                let origin =
                                  match Hashtbl.find_opt origins h.H.thread_id with
                                  | Some o when o <> H.Interactive -> o
                                  | _ -> origin_of ~automated_roots:cfg.automated_roots h
                                in
                                Hashtbl.replace origins h.H.thread_id origin;
                                if h.H.excluded <> None then
                                  skipped := { sk_key = src.H.key; sk_status = "excluded" } :: !skipped
                                else
                                  (* project is a dimension, not a container: every
                                     session goes to the central sessions base, with
                                     [project] in its turn metadata (the slug of the
                                     registered project its cwd maps to, or null).
                                     The per-project memory bases are legacy: used
                                     only when no central base exists. *)
                                  let project_of_cwd =
                                    match h.H.cwd with
                                    | None -> None
                                    | Some cwd -> (
                                        match project_for_cwd projects cwd with
                                        | Some p -> Some p
                                        | None -> project_for_worktree projects cwd)
                                  in
                                  let mapped =
                                    match central with
                                    | Some base -> (
                                        match base.Store_sig.active_generation with
                                        | Some generation -> Some (project_of_cwd, base, generation)
                                        | None -> None)
                                    | None -> (
                                        match project_of_cwd with
                                        | Some project -> (
                                            match Hashtbl.find_opt bases (Ids.memory_base_name project.Store_sig.slug) with
                                            | Some (_, base) -> (
                                                match base.Store_sig.active_generation with
                                                | Some generation -> Some (Some project, base, generation)
                                                | None -> None)
                                            | None -> None)
                                        | None -> None)
                                  in
                                  match mapped with
                                  | None -> record_skip ~engine ~fv src "unmapped"
                                  | Some (project, base, generation) -> (
                                      match A.events src with
                                      | Error _ -> record_skip ~engine ~fv src "failed"
                                      | Ok events ->
                                          let project_slug =
                                            Option.map (fun (p : Store_sig.project) -> p.slug) project
                                          in
                                          let turns =
                                            Reducer.turn_docs ~engine ~origin ~transcript:src.H.key
                                              ~project:project_slug ~limits:cfg.limits events
                                          in
                                          written :=
                                            {
                                              key = src.H.key;
                                              engine;
                                              format_version = fv;
                                              mtime_ms = src.H.mtime_ms;
                                              size_bytes = src.H.size_bytes;
                                              path = src.H.path;
                                              header = h;
                                              project;
                                              base;
                                              generation;
                                              origin;
                                              turns;
                                            }
                                            :: !written)))))
                sources)
          cfg.harnesses;
        match !failure with
        | Some e -> Error e
        | None ->
            Ok
              {
                candidates = !candidates_n;
                changed = !changed_n;
                parsed = !parsed_n;
                remaining = !remaining_n;
                failed = !failed_n;
                unmapped = !unmapped_n;
                written = List.rev !written;
                skipped = List.rev !skipped;
              }

  (** Apply one work-list item: replace the thread's turns in the active
      generation (the thread's existing rows are deleted first) and record the
      file state. A mapped thread that reduced to no turns removes the turns it
      held before and is recorded "empty". *)
  let apply_item (store : S.t) (w : t) : (unit, Err.t) result =
    let base_id = w.base.Store_sig.id in
    let gen = w.generation in
    let ( let* ) = Result.bind in
    let rec delete_docs = function
      | [] -> Ok ()
      | (d : Store_sig.search_doc) :: rest -> (
          match S.delete_path store ~base_id ~generation:gen ~path:d.path with
          | Ok () -> delete_docs rest
          | Error e -> Error e)
    in
    let* existing =
      S.list_docs_under store ~base_id ~generation:gen ~area:"turns" ~prefix:(Printf.sprintf "threads/%s/" w.header.H.thread_id)
    in
    let* () = delete_docs existing in
    let extractor = Extractor.rake_v2_memory in
    let rec upsert = function
      | [] -> Ok ()
      | (d : Store_sig.turn_doc) :: rest -> (
          match S.upsert_turn store ~base_id ~generation:gen d with
          | Ok () -> (
              (* Memory discovery (rake-v2-memory) reads phrase candidates of
                 the turn text; extract them here so a memory base's
                 discovery snapshot is not structurally empty. *)
              let phrases =
                Extractor.extract_page ~extractor ~glossary:[] ~path:d.path
                  ~content_hash:d.content_hash ~content:d.content
              in
              match
                S.replace_phrases store ~base_id ~generation:gen
                  ~extractor_version:extractor.version ~path:d.path phrases
              with
              | Ok () -> upsert rest
              | Error e -> Error e)
          | Error e -> Error e)
    in
    let* () = upsert w.turns in
    let n = List.length w.turns in
    put_state store ~engine:w.engine ~fv:w.format_version
      { H.key = w.key; mtime_ms = w.mtime_ms; size_bytes = w.size_bytes; path = w.path }
      ~status:(if n > 0 then "indexed" else "empty")
      ~thread_id:(Some w.header.H.thread_id) ~base_id:(Some base_id) ~turns:n

  (** Apply the whole work list. *)
  let apply (store : S.t) (r : sync_result) : (sync_result, Err.t) result =
    let rec loop = function
      | [] -> Ok r
      | (w : t) :: rest -> (
          match apply_item store w with
          | Ok () -> loop rest
          | Error e -> Error e)
    in
    loop r.written

  (** One memory-sync pass: plan, then apply. *)
  let sync_memory (store : S.t) ~(projects : Store_sig.project list) ~(config : config) :
      (sync_result, Err.t) result =
    match plan store ~config projects with
    | Error e -> Error e
    | Ok r -> apply store r
end
