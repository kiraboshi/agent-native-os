(** PostgreSQL implementation of [Store_sig.S] over [pgx_eio].

    One pool of connections (opened lazily by [connect]), one schema
    ([Config.schema], quoted everywhere). Transactions are explicit
    [BEGIN ISOLATION LEVEL READ COMMITTED] / [COMMIT] / [ROLLBACK];
    [with_tx] inside an open transaction runs the body under a savepoint so
    the outer transaction decides the outcome.

    Errors: PostgreSQL SQLSTATE codes and driver failures are raised as
    [Store_sig.Pg_error "<sqlstate>: <message>"]. Domain failures (missing
    rows, stale swap, lost lease, …) are [Err.t]. *)

open Store_sig

type state = {
  pool : Pool.t;
  schema : string;
  tx : bool;
  tx_conn : Pool.conn option;
  mutable savepoints : int;
}

type t = state

let qi = Migrate.qi

let sqlstate_of (msg : string) : string =
  match String.index_opt msg ':' with Some i -> String.sub msg 0 i | None -> ""

let is_sqlstate (code : string) (msg : string) : bool =
  sqlstate_of msg = code || String.starts_with ~prefix:(code ^ ":") msg

let is_unique (msg : string) = is_sqlstate "23505" msg

let is_invalid_input (msg : string) =
  is_sqlstate "22P02" msg || is_sqlstate "22007" msg || is_sqlstate "22008" msg

(** Decode one field of a row; [None] for NULL. *)
let str_opt (v : Pgx.result) : string option = Pgx.Value.to_string v

let str (v : Pgx.result) : string = Option.value ~default:"" (str_opt v)

let int_opt (v : Pgx.result) : int option = Option.bind (str_opt v) int_of_string_opt
let int_req (v : Pgx.result) : int = Option.value ~default:0 (int_opt v)
let int64_req (v : Pgx.result) : int64 = Option.value ~default:0L (Option.bind (str_opt v) Int64.of_string_opt)
let float_opt (v : Pgx.result) : float option = Option.bind (str_opt v) float_of_string_opt
let float_req (v : Pgx.result) : float = Option.value ~default:0. (float_opt v)
let bool_opt (v : Pgx.result) : bool option = Pgx.Value.to_bool v

(** PostgreSQL timestamptz text ([2026-12-30 13:00:00.123456+00]) to epoch
    seconds (UTC). *)
let parse_ts (s : string) : float option =
  let s = String.trim s in
  let n = String.length s in
  if n < 19 then None
  else
    match
      ( int_of_string_opt (String.sub s 0 4),
        int_of_string_opt (String.sub s 5 2),
        int_of_string_opt (String.sub s 8 2),
        int_of_string_opt (String.sub s 11 2),
        int_of_string_opt (String.sub s 14 2),
        int_of_string_opt (String.sub s 17 2) )
    with
    | Some y, Some mo, Some d, Some h, Some mi, Some sec -> (
        let rest = if n > 19 then String.sub s 19 (n - 19) else "" in
        let frac, tz =
          if rest <> "" && rest.[0] = '.' then (
            let i = ref 1 in
            while !i < String.length rest && rest.[!i] >= '0' && rest.[!i] <= '9' do
              incr i
            done;
            ( String.sub rest 1 (!i - 1),
              String.trim (String.sub rest !i (String.length rest - !i)) ))
          else ("", String.trim rest)
        in
        let frac_s = if frac = "" then 0. else float_of_string ("0." ^ frac) in
        let tz_offset =
          if tz = "" || tz = "Z" || tz = "UTC" then Some 0.
          else if String.length tz >= 3 && (tz.[0] = '+' || tz.[0] = '-') then
            let sign = if tz.[0] = '-' then -1. else 1. in
            let hh = int_of_string_opt (String.sub tz 1 2) in
            let mm = if String.length tz >= 5 then int_of_string_opt (String.sub tz 4 2) else Some 0 in
            match (hh, mm) with
            | Some h, Some m -> Some (sign *. float_of_int ((h * 3600) + (m * 60)))
            | _ -> None
          else None
        in
        match tz_offset with
        | None -> None
        | Some off -> (
            match Ptime.of_date_time ((y, mo, d), ((h, mi, sec), 0)) with
            | Some p -> Some (Ptime.to_float_s p -. off +. frac_s)
            | None -> None))
    | _ -> None

let ts_opt (v : Pgx.result) : float option = Option.bind (str_opt v) parse_ts

let json_opt (v : Pgx.result) : Yojson.Safe.t option =
  match str_opt v with
  | None -> None
  | Some s -> (
      match Json.of_string s with
      | Ok j -> Some j
      | Error m -> raise (Store_sig.Pg_error ("invalid json in row: " ^ m)))

(** SQL literal for a timestamptz from epoch seconds. *)
let ts_lit (x : float) : string =
  if Float.is_infinite x then (if x > 0. then "'infinity'::timestamptz" else "'-infinity'::timestamptz")
  else
    let secs = floor x in
    let p = Option.get (Ptime.of_float_s secs) in
    let frac = x -. secs in
    let (y, mo, d), ((h, mi, sec), _) = Ptime.to_date_time p in
    let base = Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02d" y mo d h mi sec in
    let frac_s = if frac > 0. then Printf.sprintf ".%06d" (int_of_float (frac *. 1e6)) else "" in
    Printf.sprintf "'%s%s+00'::timestamptz" base frac_s

(** SQL text literal. *)
let lit (s : string) : string = "'" ^ String.concat "''" (String.split_on_char '\'' s) ^ "'"

let json_lit (j : Yojson.Safe.t) : string = lit (Json.to_string j) ^ "::jsonb"

let opt_lit = function None -> "NULL" | Some s -> lit s
let opt_int = function None -> "NULL" | Some n -> string_of_int n
let opt_ts = function None -> "NULL" | Some x -> ts_lit x
let opt_json = function None -> "NULL" | Some j -> json_lit j

(** Text array literal. *)
let text_array_lit (xs : string list) : string =
  let esc s =
    let b = Buffer.create (String.length s + 2) in
    Buffer.add_char b '"';
    String.iter
      (fun c ->
        if c = '"' || c = '\\' then Buffer.add_char b '\\';
        Buffer.add_char b c)
      s;
    Buffer.add_char b '"';
    Buffer.contents b
  in
  "'{" ^ String.concat "," (List.map esc xs) ^ "}'::text[]"

(* ---- conversions between SQL text and the domain variants ---- *)

let class_to_sql = function Library -> "knowledge" | Memory -> "memory"

let class_of_sql = function
  | "knowledge" -> Ok Library
  | "memory" -> Ok Memory
  | s -> Error (Err.make (Err.Invalid_row ("knowledge_bases.class: " ^ s)) "")

let status_to_sql = function
  | Building -> "building"
  | Validating -> "validating"
  | Active -> "active"
  | Retired -> "retired"
  | Failed -> "failed"

let status_of_sql = function
  | "building" -> Ok Building
  | "validating" -> Ok Validating
  | "active" -> Ok Active
  | "retired" -> Ok Retired
  | "failed" -> Ok Failed
  | s -> Error (Err.make (Err.Invalid_row ("knowledge_index_generations.status: " ^ s)) "")

let job_kind_to_sql = function Rebuild -> "rebuild" | Retire -> "retire" | Memory_sync -> "memory-sync" | Sync -> "sync"

let job_kind_of_sql = function
  | "rebuild" -> Ok Rebuild
  | "retire" -> Ok Retire
  | "memory-sync" -> Ok Memory_sync
  | "sync" -> Ok Sync
  | s -> Error (Err.make (Err.Invalid_row ("knowledge_index_jobs.kind: " ^ s)) "")


let job_status_of_sql = function
  | "queued" -> Ok Queued
  | "running" -> Ok Running
  | "succeeded" -> Ok Succeeded
  | "failed" -> Ok Failed
  | s -> Error (Err.make (Err.Invalid_row ("knowledge_index_jobs.status: " ^ s)) "")

let cap_to_sql = function
  | Read -> "read"
  | Memory -> "memory"
  | Admin_register -> "admin:register"
  | Admin_tokens -> "admin:tokens"
  | Admin_memory -> "admin:memory"
  | Admin -> "admin"

let cap_of_sql = function
  | "read" -> Ok Read
  | "memory" -> Ok Memory
  | "admin:register" -> Ok Admin_register
  | "admin:tokens" -> Ok Admin_tokens
  | "admin:memory" -> Ok Admin_memory
  | "admin" -> Ok Admin
  | s -> Error (Err.make (Err.Invalid_row ("knowledge_token.capabilities: " ^ s)) "")

let principal_kind_to_sql = function Human -> "human" | Agent -> "agent" | Service -> "service" | Cell -> "cell"

let principal_kind_of_sql = function
  | "human" -> Ok Human
  | "agent" -> Ok Agent
  | "service" -> Ok Service
  | "cell" -> Ok Cell
  | s -> Error (Err.make (Err.Invalid_row ("knowledge_principal.kind: " ^ s)) "")

let list_map_result (f : 'a -> ('b, Err.t) result) (xs : 'a list) : ('b list, Err.t) result =
  let rec go acc = function
    | [] -> Ok (List.rev acc)
    | x :: rest -> ( match f x with Ok y -> go (y :: acc) rest | Error e -> Error e)
  in
  go [] xs

(* ---- query helpers ---- *)

(** Run [f] with a pooled connection: the pinned transaction connection when
    a transaction is open, a borrowed one otherwise. *)
let with_pool (st : state) (f : Pgx_eio.t -> 'a) : 'a =
  match st.tx_conn with
  | Some c -> f (Pool.conn c)
  | None -> Pool.with_conn st.pool (fun c -> f (Pool.conn c))

(** Run [f] inside a transaction on a per-transaction [state] record passed
    to [f]. Never mutates the caller's [st] ([tx]/[tx_conn] stay false/None on
    the root handle), so other fibres using the same store handle never run
    their SQL inside this transaction. If [st.tx] is already true (nested on
    the same fibre's handle), a savepoint is used. On any exception the
    connection is marked unhealthy and returned via [Pool.checkin] (closed,
    not reused), shielded from cancellation so slots are never leaked. *)
let transaction (st : state) (f : state -> ('a, Err.t) result) : ('a, Err.t) result =
  if st.tx then (
    let name = Printf.sprintf "agentkb_sp_%d" st.savepoints in
    st.savepoints <- st.savepoints + 1;
    let run_unit sql = with_pool st (fun q -> Pgx_eio.execute_unit q sql) in
    let rollback_sp () =
      try
        run_unit ("ROLLBACK TO SAVEPOINT " ^ name);
        run_unit ("RELEASE SAVEPOINT " ^ name)
      with
      | Store_sig.Pg_error _ | Pgx.PostgreSQL_Error _ | Eio.Io _ ->
          (match st.tx_conn with Some c -> Pool.kill st.pool c | None -> ())
    in
    with_pool st (fun q -> Pgx_eio.execute_unit q ("SAVEPOINT " ^ name));
    match f st with
    | Ok v ->
        with_pool st (fun q -> Pgx_eio.execute_unit q ("RELEASE SAVEPOINT " ^ name));
        Ok v
    | Error e ->
        Eio.Cancel.protect rollback_sp;
        Error e
    | exception (Eio.Cancel.Cancelled _ as exn) ->
        let bt = Printexc.get_raw_backtrace () in
        (match st.tx_conn with Some c -> Pool.kill st.pool c | None -> ());
        Printexc.raise_with_backtrace exn bt
    | exception exn ->
        let bt = Printexc.get_raw_backtrace () in
        Eio.Cancel.protect rollback_sp;
        Printexc.raise_with_backtrace exn bt)
  else (
    (* Pin one connection for the whole transaction on a fresh state record. *)
    let c = Pool.checkout st.pool in
    let q = Pool.conn c in
    let discard () =
      Eio.Cancel.protect (fun () ->
          Pool.kill st.pool c;
          Pool.checkin st.pool c)
    in
    (try Pgx_eio.execute_unit q "BEGIN ISOLATION LEVEL READ COMMITTED" with
    | exn ->
        let bt = Printexc.get_raw_backtrace () in
        discard ();
        Printexc.raise_with_backtrace exn bt);
    let st' =
      { pool = st.pool; schema = st.schema; tx = true; tx_conn = Some c; savepoints = 0 }
    in
    match f st' with
    | Ok v -> (
        try
          Pgx_eio.execute_unit q "COMMIT";
          Pool.checkin st.pool c;
          Ok v
        with exn ->
          let bt = Printexc.get_raw_backtrace () in
          discard ();
          Printexc.raise_with_backtrace exn bt)
    | Error e ->
        Eio.Cancel.protect (fun () ->
            let rb_ok =
              try
                Pgx_eio.execute_unit q "ROLLBACK";
                true
              with Store_sig.Pg_error _ | Pgx.PostgreSQL_Error _ | Eio.Io _ -> false
            in
            if not rb_ok then Pool.kill st.pool c;
            Pool.checkin st.pool c);
        Error e
    | exception exn ->
        let bt = Printexc.get_raw_backtrace () in
        discard ();
        Printexc.raise_with_backtrace exn bt)

let exec (st : state) (sql : string) : Pgx.row list =
  try with_pool st (fun q -> Pgx_eio.execute q sql) with
  | Pgx.PostgreSQL_Error (msg, (r : Pgx.Error_response.t)) ->
      raise (Store_sig.Pg_error (r.code ^ ": " ^ msg))


let tbl (st : state) (name : string) : string = Migrate.tbl ~schema:st.schema name

(* ---- row decoders ---- *)

let decode_project (r : Pgx.row) : project =
  match r with
  | [ id; slug; root_path; git_common_dir; default_branch; docs_path; whole_repo; owner_principal; removed_at ] ->
      {
        id = str id;
        slug = str slug;
        root_path = str root_path;
        git_common_dir = str_opt git_common_dir;
        default_branch = str_opt default_branch;
        docs_path = str_opt docs_path;
        whole_repo = Option.value ~default:false (bool_opt whole_repo);
        owner_principal = str owner_principal;
        removed_at = ts_opt removed_at;
      }
  | _ -> raise (Store_sig.Pg_error "decode_project: unexpected column count")

let project_cols =
  "id, slug, root_path, git_common_dir, default_branch, docs_path, whole_repo, owner_principal, removed_at"

let decode_base (r : Pgx.row) : (base, Err.t) result =
  match r with
  | [ id; name; class_; project_id; owner_principal; source_mode; boundary_type; source_config;
      source_last_revision; source_status; active_generation; created_at; removed_at ] -> (
      match class_of_sql (str class_) with
      | Error e -> Error e
      | Ok class_ ->
          Ok
            {
              id = str id;
              name = str name;
              class_;
              project_id = str_opt project_id;
              owner_principal = str_opt owner_principal;
              source_mode = str source_mode;
              boundary_type = str boundary_type;
              source_config = Option.value ~default:(`Assoc []) (json_opt source_config);
              source_last_revision = str_opt source_last_revision;
              source_status = str source_status;
              active_generation = int_opt active_generation;
              created_at = Option.value ~default:0. (ts_opt created_at);
              removed_at = ts_opt removed_at;
            })
  | _ -> raise (Store_sig.Pg_error "decode_base: unexpected column count")

let base_cols =
  "id, name, class, project_id, owner_principal, source_mode, boundary_type, source_config, \
   source_last_revision, source_status, active_generation, created_at, removed_at"

let decode_generation (r : Pgx.row) : (generation, Err.t) result =
  match r with
  | [ base_id; generation; status; extractor_version; processor_version; config_hash; source_revision;
      service_version; content_root; counts; validation; started_at; completed_at; activated_at;
      retired_at ] -> (
      match status_of_sql (str status) with
      | Error e -> Error e
      | Ok status ->
          Ok
            {
              base_id = str base_id;
              generation = int_req generation;
              status;
              extractor_version = str extractor_version;
              processor_version = str processor_version;
              config_hash = str config_hash;
              source_revision = str_opt source_revision;
              service_version = str service_version;
              content_root = str_opt content_root;
              counts = Option.value ~default:(`Assoc []) (json_opt counts);
              validation = json_opt validation;
              started_at = ts_opt started_at;
              completed_at = ts_opt completed_at;
              activated_at = ts_opt activated_at;
              retired_at = ts_opt retired_at;
            })
  | _ -> raise (Store_sig.Pg_error "decode_generation: unexpected column count")

let generation_cols =
  "knowledge_base_id, generation, status, extractor_version, processor_version, config_hash, \
   source_revision, service_version, content_root, counts, validation, started_at, completed_at, \
   activated_at, retired_at"

let decode_doc (area : string) (r : Pgx.row) : search_doc =
  match r with
  | [ path; title; content; content_hash; metadata ] | [ path; title; content; content_hash; metadata; _ ] ->
      { area; path = str path; title = str title; content = str content; content_hash = str content_hash;
        metadata = Option.value ~default:(`Assoc []) (json_opt metadata) }
  | _ -> raise (Store_sig.Pg_error "decode_doc: unexpected column count")

let decode_concept (r : Pgx.row) : (concept, Err.t) result =
  match r with
  | [ concept_id; path; type_; title; description; resource; tags; frontmatter; body; content_hash ] -> (
      match json_opt tags with
      | Some (`List l) -> (
          match list_map_result (function `String s -> Ok s | j -> Error (Err.make (Err.Invalid_row ("knowledge_concepts.tags: " ^ Json.to_string j)) "")) l with
          | Error e -> Error e
          | Ok tags ->
              Ok
                {
                  concept_id = str concept_id;
                  path = str path;
                  type_ = str type_;
                  title = str title;
                  description = str_opt description;
                  resource = str_opt resource;
                  tags;
                  frontmatter = Option.value ~default:(`Assoc []) (json_opt frontmatter);
                  body = str body;
                  content_hash = str content_hash;
                })
      | _ -> Error (Err.make (Err.Invalid_row "knowledge_concepts.tags is not a JSON array") ""))
  | _ -> raise (Store_sig.Pg_error "decode_concept: unexpected column count")

let concept_cols = "concept_id, path, type, title, description, resource, tags, frontmatter, body, content_hash"

let decode_edge (r : Pgx.row) : edge =
  match r with
  | [ source_concept_id; source_path; edge_type; target_concept_id; target_path; target_resource; label; metadata ] ->
      {
        source_concept_id = str source_concept_id;
        source_path = str source_path;
        edge_type = str edge_type;
        target_concept_id = str_opt target_concept_id;
        target_path = str_opt target_path;
        target_resource = str_opt target_resource;
        label = str_opt label;
        metadata = Option.value ~default:(`Assoc []) (json_opt metadata);
      }
  | _ -> raise (Store_sig.Pg_error "decode_edge: unexpected column count")

let edge_cols =
  "source_concept_id, source_path, edge_type, target_concept_id, target_path, target_resource, label, metadata"

let decode_hypertext_doc (r : Pgx.row) : hypertext_doc =
  match r with
  | [ path; processor_version; title; content_hash; byte_length; word_count; heading_count; headings ] ->
      {
        path = str path;
        processor_version = str processor_version;
        title = str title;
        content_hash = str content_hash;
        byte_length = int_req byte_length;
        word_count = int_req word_count;
        heading_count = int_req heading_count;
        headings = Option.value ~default:(`List []) (json_opt headings);
      }
  | _ -> raise (Store_sig.Pg_error "decode_hypertext_doc: unexpected column count")

let hypertext_doc_cols = "path, processor_version, title, content_hash, byte_length, word_count, heading_count, headings"

let decode_link (r : Pgx.row) : link =
  match r with
  | [ source_path; ordinal; kind; raw; label; target; target_knowledge_base; target_path; target_ref;
      anchor; line; context; resolved_exists; resolved_anchor_exists ] ->
      {
        source_path = str source_path;
        ordinal = int_req ordinal;
        kind = str kind;
        raw = str raw;
        label = str_opt label;
        target = str_opt target;
        target_knowledge_base = str_opt target_knowledge_base;
        target_path = str_opt target_path;
        target_ref = str_opt target_ref;
        anchor = str_opt anchor;
        line = int_req line;
        context = str_opt context;
        resolved_exists = Option.value ~default:false (bool_opt resolved_exists);
        resolved_anchor_exists = Option.value ~default:false (bool_opt resolved_anchor_exists);
      }
  | _ -> raise (Store_sig.Pg_error "decode_link: unexpected column count")

let link_cols =
  "source_path, ordinal, kind, raw, label, target, target_knowledge_base, target_path, target_ref, \
   anchor, line, context, resolved_exists, resolved_anchor_exists"

let decode_phrase (r : Pgx.row) : phrase_candidate =
  match r with
  | [ path; content_hash; extractor_version; phrase; normalized_phrase; concept_key; score; frequency; word_count ] ->
      {
        path = str path;
        content_hash = str content_hash;
        extractor_version = str extractor_version;
        phrase = str phrase;
        normalized_phrase = str normalized_phrase;
        concept_key = str concept_key;
        score = float_req score;
        frequency = int_req frequency;
        word_count = int_req word_count;
      }
  | _ -> raise (Store_sig.Pg_error "decode_phrase: unexpected column count")

let phrase_cols =
  "path, content_hash, extractor_version, phrase, normalized_phrase, concept_key, score, frequency, word_count"

let decode_snapshot (r : Pgx.row) : snapshot =
  match r with
  | [ extractor_version; config_hash; content_revision; status; catalog; top_concepts; concept_map; clusters; entrypoints ] ->
      {
        extractor_version = str extractor_version;
        config_hash = str config_hash;
        content_revision = str_opt content_revision;
        status = str status;
        catalog = Option.value ~default:(`List []) (json_opt catalog);
        top_concepts = Option.value ~default:(`List []) (json_opt top_concepts);
        concept_map = Option.value ~default:(`Assoc []) (json_opt concept_map);
        clusters = Option.value ~default:(`List []) (json_opt clusters);
        entrypoints = Option.value ~default:(`List []) (json_opt entrypoints);
      }
  | _ -> raise (Store_sig.Pg_error "decode_snapshot: unexpected column count")

let snapshot_cols =
  "extractor_version, config_hash, content_revision, status, catalog, top_concepts, concept_map, clusters, entrypoints"

let decode_ledger (r : Pgx.row) : ledger_row =
  match r with
  | [ address; knowledge_base; path; anchor; unit; first_revision; last_revision; git_object; first_seen_at; last_seen_at ] ->
      {
        address = str address;
        knowledge_base = str knowledge_base;
        path = str path;
        anchor = (match str_opt anchor with Some "" -> None | x -> x);
        unit = str unit;
        first_revision = str_opt first_revision;
        last_revision = str_opt last_revision;
        git_object = str_opt git_object;
        first_seen_at = Option.value ~default:0. (ts_opt first_seen_at);
        last_seen_at = Option.value ~default:0. (ts_opt last_seen_at);
      }
  | _ -> raise (Store_sig.Pg_error "decode_ledger: unexpected column count")

let ledger_cols =
  "address, knowledge_base, path, anchor, unit, first_revision, last_revision, git_object, first_seen_at, last_seen_at"

let decode_job (r : Pgx.row) : (job, Err.t) result =
  match r with
  | [ id; kind; base_id; status; priority; dedupe_key; payload; progress; result; attempts;
      max_attempts; lease_owner; lease_expires_at; available_at; created_at ] -> (
      match (job_kind_of_sql (str kind), job_status_of_sql (str status)) with
      | Error e, _ | _, Error e -> Error e
      | Ok kind, Ok status ->
          Ok
            {
              id = int64_req id;
              kind;
              base_id = str base_id;
              status;
              priority = int_req priority;
              dedupe_key = str dedupe_key;
              payload = Option.value ~default:(`Assoc []) (json_opt payload);
              progress = json_opt progress;
              result = json_opt result;
              attempts = int_req attempts;
              max_attempts = int_req max_attempts;
              lease_owner = str_opt lease_owner;
              lease_expires_at = ts_opt lease_expires_at;
              available_at = Option.value ~default:0. (ts_opt available_at);
              created_at = Option.value ~default:0. (ts_opt created_at);
            })
  | _ -> raise (Store_sig.Pg_error "decode_job: unexpected column count")

let job_cols =
  "id, kind, knowledge_base_id, status, priority, dedupe_key, payload, progress, result, attempts, \
   max_attempts, lease_owner, lease_expires_at, available_at, queued_at"

let decode_memory_file (r : Pgx.row) : memory_file =
  match r with
  | [ path; engine; format_version; mtime_ms; size_bytes; thread_id; base_id; turn_count; status ] ->
      {
        path = str path;
        engine = str engine;
        format_version = str format_version;
        mtime_ms = int64_req mtime_ms;
        size_bytes = int64_req size_bytes;
        thread_id = str_opt thread_id;
        base_id = str_opt base_id;
        turn_count = int_req turn_count;
        status = str status;
      }
  | _ -> raise (Store_sig.Pg_error "decode_memory_file: unexpected column count")

let memory_file_cols =
  "path, engine, format_version, mtime_ms, size_bytes, thread_id, knowledge_base_id, turn_count, status"

let decode_principal (r : Pgx.row) : (principal, Err.t) result =
  match r with
  | [ principal_id; kind; unix_uid; agentos_agent_id; role ] -> (
      match principal_kind_of_sql (str kind) with
      | Error e -> Error e
      | Ok kind ->
          Ok
            {
              principal_id = str principal_id;
              kind;
              unix_uid = int_opt unix_uid;
              agentos_agent_id = str_opt agentos_agent_id;
              role = str_opt role;
            })
  | _ -> raise (Store_sig.Pg_error "decode_principal: unexpected column count")

let parse_text_array (s : string) : string list =
  match Pgx.Value.to_list (Pgx.Value.of_string s) with
  | None -> raise (Store_sig.Pg_error ("invalid text array: " ^ s))
  | Some l -> List.map (fun v -> Option.value ~default:"" (Pgx.Value.to_string v)) l

let decode_token (r : Pgx.row) : (token, Err.t) result =
  match r with
  | [ token_id; token_hash; principal_id; capabilities; project_scope; memory_owner; expires_at; revoked_at ] -> (
      let parse_caps s =
        list_map_result cap_of_sql (List.filter (fun x -> x <> "") (parse_text_array s))
      in
      let parse_scope s =
        match s with
        | None -> Ok None
        | Some s -> Ok (Some (parse_text_array s))
      in
      match (parse_caps (str capabilities), parse_scope (str_opt project_scope)) with
      | Error e, _ | _, Error e -> Error e
      | Ok capabilities, Ok project_scope ->
          Ok
            {
              token_id = str token_id;
              token_hash = str token_hash;
              principal_id = str principal_id;
              capabilities;
              project_scope;
              memory_owner = str_opt memory_owner;
              expires_at = ts_opt expires_at;
              revoked_at = ts_opt revoked_at;
            })
  | _ -> raise (Store_sig.Pg_error "decode_token: unexpected column count")

let token_cols =
  "id, token_hash, principal_id, capabilities, project_scope, memory_owner, expires_at, revoked_at"

let principal_cols = "id, kind, unix_uid, agentos_agent_id, role"

(* ---- schema ---- *)

let schema_version (st : t) : (int, Err.t) result =
  match exec st (Printf.sprintf "SELECT value FROM %s WHERE key = 'schema_version'" (tbl st "schema_meta")) with
  | [] -> Ok 0
  | [ r ] -> Migrate.parse_version (str (List.nth r 0))
  | _ -> Ok 0
  | exception Store_sig.Pg_error m when is_sqlstate "42P01" m -> Ok 0

(** Run the migration in one transaction under the per-schema advisory lock.
    Refuses a schema newer than this build. *)
let migrate (st : t) : (int, Err.t) result =
  let lock = lit (Migrate.schema_lock_key ~schema:st.schema) in
  let meta = tbl st "schema_meta" in
  transaction st (fun st' ->
      let st = st' in
      exec st (Printf.sprintf "SELECT pg_advisory_xact_lock(hashtextextended(%s, 0))" lock) |> ignore;
      exec st (Printf.sprintf "CREATE SCHEMA IF NOT EXISTS %s" (qi st.schema)) |> ignore;
      exec st
        (Printf.sprintf
           "CREATE TABLE IF NOT EXISTS %s (key text PRIMARY KEY, value text NOT NULL, updated_at timestamptz DEFAULT now() NOT NULL)"
           meta)
      |> ignore;
      let stamped =
        match exec st (Printf.sprintf "SELECT value FROM %s WHERE key = 'schema_version'" meta) with
        | [ r ] -> Some (str (List.nth r 0))
        | _ -> None
      in
      let plan =
        match stamped with
        | None -> Ok `Migrate
        | Some v -> (
            match Migrate.parse_version v with
            | Error e -> Error e
            | Ok n -> Migrate.plan ~stamped:(Some n))
      in
      match plan with
      | Error e -> Error e
      | Ok `Up_to_date -> Ok Migrate.supported_version
      | Ok `Migrate -> (
          let from_version = match stamped with Some v -> (match int_of_string_opt (String.trim v) with Some n -> n | None -> 0) | None -> 0 in
          let steps = Migrate.steps_after st.schema ~from_version in
          let rec run = function
            | [] -> Ok Migrate.supported_version
            | (step : Migrate.step) :: rest -> (
                try
                  List.iter (fun sql -> ignore (exec st sql)) step.statements;
                  run rest
                with Store_sig.Pg_error m ->
                  Error
                    (Err.make
                          (Err.Schema_version
                             (Printf.sprintf "migrating schema %S to v%d failed and was rolled back: %s" st.schema step.version m)) ""))
          in
          run steps))

(* ---- projects ---- *)

let add_project (st : t) (p : project) : (project, Err.t) result =
  let sql =
    Printf.sprintf
      "INSERT INTO %s (id, slug, root_path, git_common_dir, default_branch, docs_path, whole_repo, owner_principal, removed_at) \
       VALUES (%s::uuid, %s, %s, %s, %s, %s, %s, %s, %s) RETURNING %s"
      (tbl st "knowledge_project") (lit p.id) (lit p.slug) (lit p.root_path)
      (opt_lit p.git_common_dir) (opt_lit p.default_branch) (opt_lit p.docs_path)
      (if p.whole_repo then "true" else "false")
      (lit p.owner_principal) (opt_ts p.removed_at) project_cols
  in
  try
    match exec st sql with
    | [ r ] -> Ok (decode_project r)
    | _ -> Error (Err.make Err.Internal "add_project returned no row")
  with
  | Store_sig.Pg_error m when is_unique m -> Error (Err.make Err.Conflict ("project already exists: " ^ m))
  | Store_sig.Pg_error m when is_invalid_input m -> Error (Err.make Err.Bad_ref ("invalid project: " ^ m))

let project_row st (where : string) : (project, Err.t) result =
  match exec st (Printf.sprintf "SELECT %s FROM %s WHERE %s LIMIT 1" project_cols (tbl st "knowledge_project") where) with
  | [ r ] -> Ok (decode_project r)
  | [] -> Error (Err.make Err.Unknown_project "project not found")
  | _ -> Error (Err.make Err.Ambiguous_project "project lookup is ambiguous")

let get_project (st : t) (id_or_slug : string) : (project, Err.t) result =
  match project_row st (Printf.sprintf "slug = %s" (lit id_or_slug)) with
  | Ok p -> Ok p
  | Error _ -> (
      match
        try project_row st (Printf.sprintf "id = %s::uuid" (lit id_or_slug)) with
        | Store_sig.Pg_error m when is_invalid_input m -> Error (Err.make Err.Unknown_project "project not found")
      with
      | Ok p -> Ok p
      | Error e -> Error e)

let list_projects (st : t) : (project list, Err.t) result =
  Ok
    (List.map decode_project
       (exec st
          (Printf.sprintf "SELECT %s FROM %s WHERE removed_at IS NULL ORDER BY slug" project_cols
             (tbl st "knowledge_project"))))

let remove_project (st : t) (id_or_slug : string) : (project, Err.t) result =
  match get_project st id_or_slug with
  | Error e -> Error e
  | Ok p -> (
      match
        exec st
          (Printf.sprintf "UPDATE %s SET removed_at = now(), updated_at = now() WHERE id = %s::uuid RETURNING %s"
             (tbl st "knowledge_project") (lit p.id) project_cols)
      with
      | [ r ] -> Ok (decode_project r)
      | _ -> Error (Err.make Err.Unknown_project "project not found"))

(* ---- bases ---- *)

let base_row (st : t) (where : string) : (base, Err.t) result =
  match exec st (Printf.sprintf "SELECT %s FROM %s WHERE %s LIMIT 1" base_cols (tbl st "knowledge_bases") where) with
  | [ r ] -> decode_base r
  | [] -> Error (Err.make Err.Unknown_base "base not found")
  | _ -> Error (Err.make Err.Internal "base lookup returned more than one row")

let ensure_base (st : t) (b : base) : (base, Err.t) result =
  let sql =
    Printf.sprintf
      "INSERT INTO %s (id, name, class, project_id, owner_principal, source_mode, boundary_type, source_config, source_last_revision, source_status, active_generation, removed_at) \
       VALUES (%s::uuid, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s) \
       ON CONFLICT (name) DO UPDATE SET updated_at = now() RETURNING %s"
      (tbl st "knowledge_bases") (lit b.id) (lit b.name) (lit (class_to_sql b.class_))
      (match b.project_id with None -> "NULL" | Some s -> lit s ^ "::uuid")
      (opt_lit b.owner_principal) (lit b.source_mode) (lit b.boundary_type) (json_lit b.source_config)
      (opt_lit b.source_last_revision) (lit b.source_status) (opt_int b.active_generation)
      (opt_ts b.removed_at) base_cols
  in
  try
    match exec st sql with
    | [ r ] -> decode_base r
    | _ -> Error (Err.make Err.Internal "ensure_base returned no row")
  with
  | Store_sig.Pg_error m when is_invalid_input m -> Error (Err.make Err.Bad_ref ("invalid base: " ^ m))
  | Store_sig.Pg_error m when is_unique m -> Error (Err.make Err.Conflict ("base id already exists: " ^ m))

let get_base (st : t) (name : string) : (base, Err.t) result =
  base_row st (Printf.sprintf "name = %s" (lit name))

let get_base_by_id (st : t) (id : string) : (base, Err.t) result =
  match
    try base_row st (Printf.sprintf "id = %s::uuid" (lit id)) with
    | Store_sig.Pg_error m when is_invalid_input m -> Error (Err.make Err.Unknown_base "base not found")
  with
  | r -> r

let list_bases (st : t) : (base list, Err.t) result =
  list_map_result decode_base
    (exec st (Printf.sprintf "SELECT %s FROM %s ORDER BY name" base_cols (tbl st "knowledge_bases")))

let set_active_generation (st : t) ~(base_id : string) (g : int) : (unit, Err.t) result =
  match
    try
      exec st
        (Printf.sprintf "UPDATE %s SET active_generation = %d, updated_at = now() WHERE id = %s::uuid RETURNING id"
           (tbl st "knowledge_bases") g (lit base_id))
    with Store_sig.Pg_error m when is_invalid_input m -> []
  with
  | [ _ ] -> Ok ()
  | _ -> Error (Err.make Err.Unknown_base ("base not found: " ^ base_id))

let set_source_revision (st : t) ~(base_id : string) (rev : string) : (unit, Err.t) result =
  match
    try
      exec st
        (Printf.sprintf
           "UPDATE %s SET source_last_revision = %s, source_last_synced_at = now(), source_status = 'synced', source_last_error = NULL, updated_at = now() WHERE id = %s::uuid RETURNING id"
           (tbl st "knowledge_bases") (lit rev) (lit base_id))
    with Store_sig.Pg_error m when is_invalid_input m -> []
  with
  | [ _ ] -> Ok ()
  | _ -> Error (Err.make Err.Unknown_base ("base not found: " ^ base_id))

let mark_source_synced (st : t) ~(base_id : string) : (unit, Err.t) result =
  match
    try
      exec st
        (Printf.sprintf
           "UPDATE %s SET source_last_synced_at = now(), source_status = 'synced', source_last_error = NULL, updated_at = now() WHERE id = %s::uuid RETURNING id"
           (tbl st "knowledge_bases") (lit base_id))
    with Store_sig.Pg_error m when is_invalid_input m -> []
  with
  | [ _ ] -> Ok ()
  | _ -> Error (Err.make Err.Unknown_base ("base not found: " ^ base_id))

let remove_base (st : t) (id_or_name : string) : (base, Err.t) result =
  let found =
    match base_row st (Printf.sprintf "name = %s" (lit id_or_name)) with
    | Ok b -> Ok b
    | Error _ -> (
        try base_row st (Printf.sprintf "id = %s::uuid" (lit id_or_name)) with
        | Store_sig.Pg_error m when is_invalid_input m ->
            Error (Err.make Err.Unknown_base ("base not found: " ^ id_or_name)))
  in
  match found with
  | Error e -> Error e
  | Ok b -> (
      match
        exec st
          (Printf.sprintf
             "UPDATE %s SET removed_at = COALESCE(removed_at, now()), source_status = 'removed', updated_at = now() WHERE id = %s::uuid RETURNING %s"
             (tbl st "knowledge_bases") (lit b.id) base_cols)
      with
      | [ r ] -> decode_base r
      | _ -> Error (Err.make Err.Unknown_base ("base not found: " ^ id_or_name)))

(* ---- generations ---- *)


let create_generation (st : t) (g : generation) : (generation, Err.t) result =
  let sql =
    Printf.sprintf
      "INSERT INTO %s (knowledge_base_id, generation, status, extractor_version, processor_version, config_hash, source_revision, service_version, content_root, counts, validation, started_at, completed_at, activated_at, retired_at) \
       VALUES (%s::uuid, %d, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s) RETURNING %s"
      (tbl st "knowledge_index_generations") (lit g.base_id) g.generation (lit (status_to_sql g.status))
      (lit g.extractor_version) (lit g.processor_version) (lit g.config_hash) (opt_lit g.source_revision)
      (lit g.service_version) (opt_lit g.content_root) (json_lit g.counts) (opt_json g.validation)
      (opt_ts g.started_at) (opt_ts g.completed_at) (opt_ts g.activated_at) (opt_ts g.retired_at)
      generation_cols
  in
  try
    transaction st (fun st' ->
        let st = st' in
        (* Creating a generation is a plain insert; the caller marks stale
           builds failed (the rebuild flow does so explicitly). The schema's
           partial unique indexes keep at most one building and one validating
           generation per base. *)
        match exec st sql with
        | [ r ] -> decode_generation r
        | _ -> Error (Err.make Err.Internal "create_generation returned no row"))
  with
  | Store_sig.Pg_error m when is_unique m ->
      Error (Err.make Err.Conflict ("generation already exists or a build is in progress: " ^ m))
  | Store_sig.Pg_error m when is_invalid_input m -> Error (Err.make Err.Bad_ref ("invalid generation: " ^ m))

let get_generation (st : t) ~(base_id : string) (g : int) : (generation, Err.t) result =
  match
    exec st
      (Printf.sprintf "SELECT %s FROM %s WHERE knowledge_base_id = %s::uuid AND generation = %d"
         generation_cols (tbl st "knowledge_index_generations") (lit base_id) g)
  with
  | [ r ] -> decode_generation r
  | [] -> Error (Err.make Err.Not_found (Printf.sprintf "generation %d not found" g))
  | _ -> Error (Err.make Err.Internal "get_generation returned more than one row")

let list_generations (st : t) ~(base_id : string) : (generation list, Err.t) result =
  list_map_result decode_generation
    (exec st
       (Printf.sprintf "SELECT %s FROM %s WHERE knowledge_base_id = %s::uuid ORDER BY generation"
          generation_cols (tbl st "knowledge_index_generations") (lit base_id)))

(** Update status/counts/validation/content_root/source_revision; [None]
    keeps the stored value. Timestamps follow the status. *)
let update_generation (st : t) ~(base_id : string) (g : int) ~(status : generation_status)
    ~(counts : Yojson.Safe.t option) ~(validation : Yojson.Safe.t option) ~(content_root : string option)
    ~(source_revision : string option) : (unit, Err.t) result =
  let sets =
    [
      "status = " ^ lit (status_to_sql status);
      (match counts with None -> "counts = counts" | Some j -> "counts = " ^ json_lit j);
      (match validation with None -> "validation = validation" | Some j -> "validation = " ^ json_lit j);
      (match content_root with None -> "content_root = content_root" | Some s -> "content_root = " ^ lit s);
      (match source_revision with None -> "source_revision = source_revision" | Some s -> "source_revision = " ^ lit s);
      (match status with
      | Validating -> "completed_at = now()"
      | Active -> "activated_at = coalesce(activated_at, now()), completed_at = coalesce(completed_at, now())"
      | Retired -> "retired_at = coalesce(retired_at, now())"
      | Failed -> "completed_at = coalesce(completed_at, now())"
      | Building -> "completed_at = completed_at");
      "updated_at = now()";
    ]
  in
  let sql =
    Printf.sprintf "UPDATE %s SET %s WHERE knowledge_base_id = %s::uuid AND generation = %d RETURNING id"
      (tbl st "knowledge_index_generations") (String.concat ", " sets) (lit base_id) g
  in
  (* One validating generation per base: moving a generation to validating
     demotes any other validating generation of the same base to building
     in the same transaction. *)
  let demote_other_validating (st : state) () =
    match status with
    | Validating ->
        ignore
          (exec st
             (Printf.sprintf
                "UPDATE %s SET status = 'building', updated_at = now() WHERE knowledge_base_id = %s::uuid AND generation <> %d AND status = 'validating'"
                (tbl st "knowledge_index_generations") (lit base_id) g))
    | _ -> ()
  in
  try
    transaction st (fun st' ->
        let st = st' in
        (* the target must exist before anything is demoted *)
        let exists =
          match
            exec st
              (Printf.sprintf "SELECT 1 FROM %s WHERE knowledge_base_id = %s::uuid AND generation = %d"
                 (tbl st "knowledge_index_generations") (lit base_id) g)
          with
          | [ _ ] -> true
          | _ -> false
        in
        if not exists then Error (Err.make Err.Not_found (Printf.sprintf "generation %d not found" g))
        else (
          demote_other_validating st ();
          match exec st sql with
          | [ _ ] -> Ok ()
          | _ -> Error (Err.make Err.Not_found (Printf.sprintf "generation %d not found" g))))
  with Store_sig.Pg_error m when is_unique m ->
    Error (Err.make Err.Conflict ("generation status conflict: " ^ m))

(** Atomic swap: under the per-base advisory lock, check the new generation
    is [Validating], the active pointer is [expected_active] and the source
    revision is [expected_revision]; then retire the previous active,
    activate the new one and move the pointer. A mismatch is [Conflict]
    ("stale: …"). *)
let swap_generation (st : t) ~(base_id : string) ~(new_generation : int)
    ~(expected_active : int option) ~(expected_revision : string option) : (unit, Err.t) result =
  let lock = lit (Migrate.base_lock_key base_id) in
  transaction st (fun st' ->
      let st = st' in
      exec st (Printf.sprintf "SELECT pg_advisory_xact_lock(hashtextextended(%s, 0))" lock) |> ignore;
      match
        try
          exec st
            (Printf.sprintf "SELECT active_generation, source_last_revision FROM %s WHERE id = %s::uuid FOR UPDATE"
               (tbl st "knowledge_bases") (lit base_id))
        with Store_sig.Pg_error m when is_invalid_input m -> []
      with
      | [] -> Error (Err.make Err.Unknown_base ("base not found: " ^ base_id))
      | [ r ] -> (
          let active = int_opt (List.nth r 0) in
          let rev = str_opt (List.nth r 1) in
          if active <> expected_active then
            Error
              (Err.make Err.Conflict
                 (Printf.sprintf "stale: active generation moved (expected %s, found %s)"
                    (Option.value ~default:"none" (Option.map string_of_int expected_active))
                    (Option.value ~default:"none" (Option.map string_of_int active))))
          else if rev <> expected_revision then
            Error (Err.make Err.Conflict "stale: source revision advanced during the build")
          else
            match
              exec st
                (Printf.sprintf "SELECT status FROM %s WHERE knowledge_base_id = %s::uuid AND generation = %d"
                   (tbl st "knowledge_index_generations") (lit base_id) new_generation)
            with
            | [] -> Error (Err.make Err.Not_found (Printf.sprintf "generation %d not found" new_generation))
            | [ s ] when str (List.nth s 0) = "validating" -> (
                (match expected_active with
                | Some prev ->
                    exec st
                      (Printf.sprintf
                         "UPDATE %s SET status = 'retired', retired_at = now(), updated_at = now() WHERE knowledge_base_id = %s::uuid AND generation = %d AND status = 'active'"
                         (tbl st "knowledge_index_generations") (lit base_id) prev)
                    |> ignore
                | None -> ());
                exec st
                  (Printf.sprintf
                     "UPDATE %s SET status = 'active', activated_at = now(), completed_at = coalesce(completed_at, now()), updated_at = now() WHERE knowledge_base_id = %s::uuid AND generation = %d"
                     (tbl st "knowledge_index_generations") (lit base_id) new_generation)
                |> ignore;
                exec st
                  (Printf.sprintf "UPDATE %s SET active_generation = %d, updated_at = now() WHERE id = %s::uuid"
                     (tbl st "knowledge_bases") new_generation (lit base_id))
                |> ignore;
                Ok ())
            | [ s ] ->
                Error
                  (Err.make Err.Conflict
                     (Printf.sprintf "generation %d is %s, not validating" new_generation (str (List.nth s 0))))
            | _ -> Error (Err.make Err.Internal "swap_generation: duplicate generation rows")
          | exception Store_sig.Pg_error m when is_unique m ->
              Error (Err.make Err.Conflict ("swap conflict: " ^ m)))
      | _ -> Error (Err.make Err.Internal "swap_generation: base lookup returned multiple rows"))

let derived_tables =
  [
    "knowledge_search_documents";
    "knowledge_index_states";
    "knowledge_concepts";
    "knowledge_edges";
    "knowledge_source_files";
    "knowledge_source_sync_runs";
    "knowledge_phrase_candidates";
    "knowledge_discovery_snapshots";
    "knowledge_hypertext_documents";
    "knowledge_hypertext_links";
  ]

let bm25_index_name (base_id : string) (generation : int) : string =
  let kb =
    String.lowercase_ascii base_id |> String.to_seq
    |> Seq.filter (fun c -> (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9'))
    |> String.of_seq
  in
  Printf.sprintf "ix_kn_bm25t_%s_g%d" kb generation

(** Delete up to [limit] derived rows of one generation across the derived
    tables. Never touches the active generation. *)
let drop_generation_rows (st : t) ~(base_id : string) (g : int) ~(limit : int) : (int, Err.t) result =
  let active =
    match exec st (Printf.sprintf "SELECT active_generation FROM %s WHERE id = %s::uuid" (tbl st "knowledge_bases") (lit base_id)) with
    | [ r ] -> int_opt (List.nth r 0)
    | _ -> None
  in
  if active = Some g then Error (Err.make Err.Conflict (Printf.sprintf "refusing to drop the active generation %d" g))
  else
    let rec loop remaining acc tables =
      if remaining <= 0 then acc
      else
        match tables with
        | [] -> acc
        | t :: rest ->
            let sql =
              Printf.sprintf
                "WITH doomed AS (SELECT ctid FROM %s WHERE knowledge_base_id = %s::uuid AND generation = %d LIMIT %d) DELETE FROM %s WHERE ctid IN (SELECT ctid FROM doomed) RETURNING 1"
                (tbl st t) (lit base_id) g remaining (tbl st t)
            in
            let n = List.length (exec st sql) in
            if n = 0 then loop remaining acc rest else loop (remaining - n) (acc + n) (t :: rest)
    in
    Ok (loop (max 0 limit) 0 derived_tables)

let delete_generation (st : t) ~(base_id : string) (g : int) : (unit, Err.t) result =
  transaction st (fun st' ->
      let st = st' in
      let active =
        match exec st (Printf.sprintf "SELECT active_generation FROM %s WHERE id = %s::uuid" (tbl st "knowledge_bases") (lit base_id)) with
        | [ r ] -> int_opt (List.nth r 0)
        | _ -> None
      in
      if active = Some g then
        Error (Err.make Err.Conflict (Printf.sprintf "refusing to delete the active generation %d" g))
      else
        match
          exec st
            (Printf.sprintf "DELETE FROM %s WHERE knowledge_base_id = %s::uuid AND generation = %d RETURNING 1"
               (tbl st "knowledge_index_generations") (lit base_id) g)
        with
        | [] -> Error (Err.make Err.Not_found (Printf.sprintf "generation %d not found" g))
        | _ ->
            exec st (Printf.sprintf "DROP INDEX IF EXISTS %s" (Migrate.tbl ~schema:st.schema (bm25_index_name base_id g))) |> ignore;
            Ok ())

(* ---- derived rows (generation-scoped) ---- *)

let upsert_page (st : t) ~(base_id : string) ~(generation : int) (p : page) : (unit, Err.t) result =
  let sql =
    Printf.sprintf
      "INSERT INTO %s (knowledge_base_id, generation, area, path, title, content, content_hash, metadata) \
       VALUES (%s::uuid, %d, 'pages', %s, %s, %s, %s, %s) \
       ON CONFLICT (knowledge_base_id, generation, area, path) DO UPDATE SET title = EXCLUDED.title, \
         content = EXCLUDED.content, content_hash = EXCLUDED.content_hash, metadata = EXCLUDED.metadata, \
         indexed_at = now(), updated_at = now()"
      (tbl st "knowledge_search_documents") (lit base_id) generation (lit p.path) (lit p.title)
      (lit p.content) (lit p.content_hash) (json_lit p.metadata)
  in
  try
    exec st sql |> ignore;
    Ok ()
  with Store_sig.Pg_error m when is_invalid_input m -> Error (Err.make Err.Bad_ref ("invalid page: " ^ m))

let upsert_turn (st : t) ~(base_id : string) ~(generation : int) (t : turn_doc) : (unit, Err.t) result =
  let sql =
    Printf.sprintf
      "INSERT INTO %s (knowledge_base_id, generation, area, path, title, content, content_hash, metadata) \
       VALUES (%s::uuid, %d, 'turns', %s, %s, %s, %s, %s) \
       ON CONFLICT (knowledge_base_id, generation, area, path) DO UPDATE SET title = EXCLUDED.title, \
         content = EXCLUDED.content, content_hash = EXCLUDED.content_hash, metadata = EXCLUDED.metadata, \
         indexed_at = now(), updated_at = now()"
      (tbl st "knowledge_search_documents") (lit base_id) generation (lit t.path) (lit t.title)
      (lit t.content) (lit t.content_hash) (json_lit t.metadata)
  in
  try
    exec st sql |> ignore;
    Ok ()
  with Store_sig.Pg_error m when is_invalid_input m -> Error (Err.make Err.Bad_ref ("invalid turn: " ^ m))

(** Delete a path's derived rows (search document, concepts, edges, phrases,
    hypertext document and links) in one generation. *)
let delete_path (st : t) ~(base_id : string) ~(generation : int) ~(path : string) : (unit, Err.t) result =
  transaction st (fun st' ->
      let st = st' in
      let where = Printf.sprintf "knowledge_base_id = %s::uuid AND generation = %d" (lit base_id) generation in
      let p = lit path in
      List.iter
        (fun sql -> exec st sql |> ignore)
        [
          Printf.sprintf "DELETE FROM %s WHERE %s AND path = %s" (tbl st "knowledge_search_documents") where p;
          Printf.sprintf "DELETE FROM %s WHERE %s AND path = %s" (tbl st "knowledge_concepts") where p;
          Printf.sprintf "DELETE FROM %s WHERE %s AND (source_path = %s OR target_path = %s)" (tbl st "knowledge_edges") where p p;
          Printf.sprintf "DELETE FROM %s WHERE %s AND path = %s" (tbl st "knowledge_phrase_candidates") where p;
          Printf.sprintf "DELETE FROM %s WHERE %s AND path = %s" (tbl st "knowledge_hypertext_documents") where p;
          Printf.sprintf "DELETE FROM %s WHERE %s AND source_path = %s" (tbl st "knowledge_hypertext_links") where p;
        ];
      Ok ())

let list_paths (st : t) ~(base_id : string) ~(generation : int) : (string list, Err.t) result =
  Ok
    (List.map (fun r -> str (List.nth r 0))
       (exec st
          (Printf.sprintf
             "SELECT path FROM %s WHERE knowledge_base_id = %s::uuid AND generation = %d ORDER BY area, path"
             (tbl st "knowledge_search_documents") (lit base_id) generation)))

let area_ok (area : string) : (string, Err.t) result =
  match area with
  | "pages" | "turns" -> Ok area
  | _ -> Error (Err.make Err.Unknown_kind ("unknown area: " ^ area))

let get_doc (st : t) ~(base_id : string) ~(generation : int) ~(area : string) ~(path : string) :
    (search_doc, Err.t) result =
  match area_ok area with
  | Error e -> Error e
  | Ok area -> (
      match
        exec st
          (Printf.sprintf
             "SELECT path, title, content, content_hash, metadata FROM %s WHERE knowledge_base_id = %s::uuid AND generation = %d AND area = %s AND path = %s"
             (tbl st "knowledge_search_documents") (lit base_id) generation (lit area) (lit path))
      with
      | [ r ] -> Ok (decode_doc area r)
      | [] -> Error (Err.make Err.Not_found ("document not found: " ^ area ^ ":" ^ path))
      | _ -> Error (Err.make Err.Internal "get_doc returned more than one row"))

(** Documents of one area whose path equals [prefix] or starts with
    [prefix ^ "/"]. *)
let list_docs_under (st : t) ~(base_id : string) ~(generation : int) ~(area : string) ~(prefix : string) :
    (search_doc list, Err.t) result =
  match area_ok area with
  | Error e -> Error e
  | Ok area ->
      let prefix = normalize_prefix prefix in
      let cond =
        if prefix = "" then "true"
        else
          Printf.sprintf "(path = %s OR left(path, %d) = %s)" (lit prefix) (String.length prefix + 1)
            (lit (prefix ^ "/"))
      in
      Ok
        (List.map (decode_doc area)
           (exec st
              (Printf.sprintf
                 "SELECT path, title, content, content_hash, metadata FROM %s WHERE knowledge_base_id = %s::uuid AND generation = %d AND area = %s AND %s ORDER BY path"
                 (tbl st "knowledge_search_documents") (lit base_id) generation (lit area) cond)))

let page_count (st : t) ~(base_id : string) ~(generation : int) : (int, Err.t) result =
  match
    exec st
      (Printf.sprintf "SELECT count(*) FROM %s WHERE knowledge_base_id = %s::uuid AND generation = %d AND area = 'pages'"
         (tbl st "knowledge_search_documents") (lit base_id) generation)
  with
  | [ r ] -> Ok (int_req (List.nth r 0))
  | _ -> Ok 0

let replace_concepts (st : t) ~(base_id : string) ~(generation : int) ~(concepts : concept list)
    ~(edges : edge list) : (unit, Err.t) result =
  transaction st (fun st' ->
      let st = st' in
      let where = Printf.sprintf "knowledge_base_id = %s::uuid AND generation = %d" (lit base_id) generation in
      exec st (Printf.sprintf "DELETE FROM %s WHERE %s" (tbl st "knowledge_concepts") where) |> ignore;
      exec st (Printf.sprintf "DELETE FROM %s WHERE %s" (tbl st "knowledge_edges") where) |> ignore;
      List.iter
        (fun (c : concept) ->
          exec st
            (Printf.sprintf
               "INSERT INTO %s (knowledge_base_id, generation, concept_id, path, type, title, description, resource, tags, frontmatter, body, content_hash) \
                VALUES (%s::uuid, %d, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)"
               (tbl st "knowledge_concepts") (lit base_id) generation (lit c.concept_id) (lit c.path)
               (lit c.type_) (lit c.title) (opt_lit c.description) (opt_lit c.resource)
               (json_lit (`List (List.map (fun s -> `String s) c.tags)))
               (json_lit c.frontmatter) (lit c.body) (lit c.content_hash))
          |> ignore)
        concepts;
      List.iter
        (fun (e : edge) ->
          exec st
            (Printf.sprintf
               "INSERT INTO %s (knowledge_base_id, generation, source_concept_id, source_path, edge_type, target_concept_id, target_path, target_resource, label, metadata) \
                VALUES (%s::uuid, %d, %s, %s, %s, %s, %s, %s, %s, %s)"
               (tbl st "knowledge_edges") (lit base_id) generation (lit e.source_concept_id)
               (lit e.source_path) (lit e.edge_type) (opt_lit e.target_concept_id) (opt_lit e.target_path)
               (opt_lit e.target_resource) (opt_lit e.label) (json_lit e.metadata))
          |> ignore)
        edges;
      Ok ())

let list_concepts (st : t) ~(base_id : string) ~(generation : int) : (concept list, Err.t) result =
  list_map_result decode_concept
    (exec st
       (Printf.sprintf "SELECT %s FROM %s WHERE knowledge_base_id = %s::uuid AND generation = %d ORDER BY concept_id, path"
          concept_cols (tbl st "knowledge_concepts") (lit base_id) generation))

let list_edges (st : t) ~(base_id : string) ~(generation : int) : (edge list, Err.t) result =
  Ok
    (List.map decode_edge
       (exec st
          (Printf.sprintf "SELECT %s FROM %s WHERE knowledge_base_id = %s::uuid AND generation = %d ORDER BY source_concept_id, edge_type, target_concept_id NULLS FIRST, target_path NULLS FIRST, target_resource NULLS FIRST"
             edge_cols (tbl st "knowledge_edges") (lit base_id) generation)))

let replace_hypertext (st : t) ~(base_id : string) ~(generation : int) ~(docs : hypertext_doc list)
    ~(links : link list) : (unit, Err.t) result =
  transaction st (fun st' ->
      let st = st' in
      let where = Printf.sprintf "knowledge_base_id = %s::uuid AND generation = %d" (lit base_id) generation in
      exec st (Printf.sprintf "DELETE FROM %s WHERE %s" (tbl st "knowledge_hypertext_documents") where) |> ignore;
      exec st (Printf.sprintf "DELETE FROM %s WHERE %s" (tbl st "knowledge_hypertext_links") where) |> ignore;
      List.iter
        (fun (d : hypertext_doc) ->
          exec st
            (Printf.sprintf
               "INSERT INTO %s (knowledge_base_id, generation, path, processor_version, title, content_hash, byte_length, word_count, heading_count, headings) \
                VALUES (%s::uuid, %d, %s, %s, %s, %s, %d, %d, %d, %s)"
               (tbl st "knowledge_hypertext_documents") (lit base_id) generation (lit d.path)
               (lit d.processor_version) (lit d.title) (lit d.content_hash) d.byte_length d.word_count
               d.heading_count (json_lit d.headings))
          |> ignore)
        docs;
      List.iter
        (fun (l : link) ->
          exec st
            (Printf.sprintf
               "INSERT INTO %s (knowledge_base_id, generation, source_path, processor_version, ordinal, kind, raw, label, target, target_knowledge_base, target_path, target_ref, anchor, line, context, resolved_exists, resolved_anchor_exists) \
                VALUES (%s::uuid, %d, %s, %s, %d, %s, %s, %s, %s, %s, %s, %s, %s, %d, %s, %s, %s)"
               (tbl st "knowledge_hypertext_links") (lit base_id) generation (lit l.source_path)
               (lit "hypertext-v1") l.ordinal (lit l.kind) (lit l.raw) (opt_lit l.label) (opt_lit l.target)
               (opt_lit l.target_knowledge_base) (opt_lit l.target_path) (opt_lit l.target_ref)
               (opt_lit l.anchor) l.line (opt_lit l.context)
               (if l.resolved_exists then "true" else "false")
               (if l.resolved_anchor_exists then "true" else "false"))
          |> ignore)
        links;
      Ok ())

let list_hypertext_docs (st : t) ~(base_id : string) ~(generation : int) : (hypertext_doc list, Err.t) result =
  Ok
    (List.map decode_hypertext_doc
       (exec st
          (Printf.sprintf "SELECT %s FROM %s WHERE knowledge_base_id = %s::uuid AND generation = %d ORDER BY path, processor_version"
             hypertext_doc_cols (tbl st "knowledge_hypertext_documents") (lit base_id) generation)))

let list_links_where st ~base_id ~generation (cond : string) : (link list, Err.t) result =
  Ok
    (List.map decode_link
       (exec st
          (Printf.sprintf
             "SELECT %s FROM %s WHERE knowledge_base_id = %s::uuid AND generation = %d AND %s ORDER BY source_path, processor_version, ordinal"
             link_cols (tbl st "knowledge_hypertext_links") (lit base_id) generation cond)))

let list_links_from (st : t) ~(base_id : string) ~(generation : int) ~(path : string) : (link list, Err.t) result =
  list_links_where st ~base_id ~generation (Printf.sprintf "source_path = %s" (lit path))

let list_links_to (st : t) ~(base_id : string) ~(generation : int) ~(target_path : string) :
    (link list, Err.t) result =
  list_links_where st ~base_id ~generation (Printf.sprintf "target_path = %s" (lit target_path))

let list_unresolved_links (st : t) ~(base_id : string) ~(generation : int) : (link list, Err.t) result =
  list_links_where st ~base_id ~generation
    "(resolved_exists = false OR resolved_anchor_exists = false)"

let replace_phrases (st : t) ~(base_id : string) ~(generation : int) ~(extractor_version : string)
    ~(path : string) (phrases : phrase_candidate list) : (unit, Err.t) result =
  transaction st (fun st' ->
      let st = st' in
      exec st
        (Printf.sprintf
           "DELETE FROM %s WHERE knowledge_base_id = %s::uuid AND generation = %d AND extractor_version = %s AND path = %s"
           (tbl st "knowledge_phrase_candidates") (lit base_id) generation (lit extractor_version) (lit path))
      |> ignore;
      List.iter
        (fun (p : phrase_candidate) ->
          exec st
            (Printf.sprintf
               "INSERT INTO %s (knowledge_base_id, generation, path, content_hash, extractor_version, phrase, normalized_phrase, concept_key, score, frequency, word_count) \
                VALUES (%s::uuid, %d, %s, %s, %s, %s, %s, %s, %s, %d, %d)"
               (tbl st "knowledge_phrase_candidates") (lit base_id) generation (lit p.path)
               (lit p.content_hash) (lit extractor_version) (lit p.phrase) (lit p.normalized_phrase)
               (lit p.concept_key) (Float.to_string p.score) p.frequency p.word_count)
          |> ignore)
        phrases;
      Ok ())

let list_phrases (st : t) ~(base_id : string) ~(generation : int) ~(extractor_version : string) :
    (phrase_candidate list, Err.t) result =
  Ok
    (List.map decode_phrase
       (exec st
          (Printf.sprintf
             "SELECT %s FROM %s WHERE knowledge_base_id = %s::uuid AND generation = %d AND extractor_version = %s ORDER BY path, normalized_phrase"
             phrase_cols (tbl st "knowledge_phrase_candidates") (lit base_id) generation
             (lit extractor_version))))

let get_snapshot (st : t) ~(base_id : string) ~(generation : int) : (snapshot option, Err.t) result =
  match
    exec st
      (Printf.sprintf
         "SELECT %s FROM %s WHERE knowledge_base_id = %s::uuid AND generation = %d ORDER BY generated_at DESC, id LIMIT 1"
         snapshot_cols (tbl st "knowledge_discovery_snapshots") (lit base_id) generation)
  with
  | [ r ] -> Ok (Some (decode_snapshot r))
  | [] -> Ok None
  | _ -> Ok None

let put_snapshot (st : t) ~(base_id : string) ~(generation : int) (s : snapshot) : (unit, Err.t) result =
  let sql =
    Printf.sprintf
      "INSERT INTO %s (knowledge_base_id, generation, extractor_version, config_hash, content_revision, status, catalog, top_concepts, concept_map, clusters, entrypoints) \
       VALUES (%s::uuid, %d, %s, %s, %s, %s, %s, %s, %s, %s, %s) \
       ON CONFLICT (knowledge_base_id, generation, extractor_version, config_hash) DO UPDATE SET \
         content_revision = EXCLUDED.content_revision, status = EXCLUDED.status, catalog = EXCLUDED.catalog, \
         top_concepts = EXCLUDED.top_concepts, concept_map = EXCLUDED.concept_map, clusters = EXCLUDED.clusters, \
         entrypoints = EXCLUDED.entrypoints, generated_at = now(), last_error = NULL, updated_at = now()"
      (tbl st "knowledge_discovery_snapshots") (lit base_id) generation (lit s.extractor_version)
      (lit s.config_hash) (opt_lit s.content_revision) (lit s.status) (json_lit s.catalog)
      (json_lit s.top_concepts) (json_lit s.concept_map) (json_lit s.clusters) (json_lit s.entrypoints)
  in
  exec st sql |> ignore;
  Ok ()

(* ---- content ledger (never generation-scoped) ---- *)

let record_ledger (st : t) (r : ledger_row) : (unit, Err.t) result =
  let anchor = Option.value ~default:"" r.anchor in
  let sql =
    Printf.sprintf
      "INSERT INTO %s (address, knowledge_base, path, anchor, unit, first_revision, last_revision, git_object, first_seen_at, last_seen_at) \
       VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s) \
       ON CONFLICT (address, knowledge_base, path, anchor) DO UPDATE SET \
         last_revision = coalesce(EXCLUDED.last_revision, %s.last_revision), \
         git_object = coalesce(EXCLUDED.git_object, %s.git_object), \
         last_seen_at = greatest(%s.last_seen_at, EXCLUDED.last_seen_at)"
      (tbl st "knowledge_content_ledger") (lit r.address) (lit r.knowledge_base) (lit r.path) (lit anchor)
      (lit r.unit) (opt_lit r.first_revision) (opt_lit r.last_revision) (opt_lit r.git_object)
      (ts_lit r.first_seen_at) (ts_lit r.last_seen_at)
      (tbl st "knowledge_content_ledger") (tbl st "knowledge_content_ledger")
      (tbl st "knowledge_content_ledger")
  in
  exec st sql |> ignore;
  Ok ()

let lookup_ledger (st : t) ~(address : string) : (ledger_row list, Err.t) result =
  Ok
    (List.map decode_ledger
       (exec st
          (Printf.sprintf "SELECT %s FROM %s WHERE address = %s ORDER BY knowledge_base, path, anchor"
             ledger_cols (tbl st "knowledge_content_ledger") (lit address))))

(* ---- search ---- *)

let index_exists (st : t) (index_name : string) : bool =
  exec st
    (Printf.sprintf
       "SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = %s AND c.relname = %s AND c.relkind = 'i'"
       (lit st.schema) (lit index_name))
  <> []

let bm25_index_ready (st : t) ~(base_id : string) ~(generation : int) ~(index_name : string) :
    (bool, Err.t) result =
  ignore (base_id, generation);
  Ok (index_exists st index_name)

let substring (haystack : string) (needle : string) : bool =
  let n = String.length haystack and k = String.length needle in
  let rec go i = i + k <= n && (String.sub haystack i k = needle || go (i + 1)) in
  k = 0 || go 0

let is_corrupt_bm25 (m : string) : bool =
  let lc = String.lowercase_ascii m in
  substring lc "corrupt" || substring lc "reindex"

let is_missing_bm25 (m : string) : bool =
  let lc = String.lowercase_ascii m in
  substring lc "to_bm25query" || substring lc "does not exist" || substring lc "operator does not exist"
  || substring lc "pg_textsearch"

(** Create the per-base, per-generation partial BM25 index (if absent) and
    record its lifecycle in [knowledge_index_states] under
    [per_graph_bm25_title]. *)
let ensure_bm25_index (st : t) ~(base_id : string) ~(generation : int) ~(index_name : string) :
    (unit, Err.t) result =
  let kind = "per_graph_bm25_title" in
  let count =
    match
      exec st
        (Printf.sprintf "SELECT count(*) FROM %s WHERE knowledge_base_id = %s::uuid AND generation = %d"
           (tbl st "knowledge_search_documents") (lit base_id) generation)
    with
    | [ r ] -> int_req (List.nth r 0)
    | _ -> 0
  in
  let set_state status err =
    exec st
      (Printf.sprintf
         "INSERT INTO %s (knowledge_base_id, generation, index_kind, index_name, status, document_count, last_built_at, last_error) \
          VALUES (%s::uuid, %d, %s, %s, %s, %d, CASE WHEN %s = 'ready' THEN now() ELSE NULL END, %s) \
          ON CONFLICT (knowledge_base_id, generation, index_kind) DO UPDATE SET index_name = EXCLUDED.index_name, \
            status = EXCLUDED.status, document_count = EXCLUDED.document_count, \
            last_built_at = coalesce(EXCLUDED.last_built_at, %s.last_built_at), \
            last_error = EXCLUDED.last_error, updated_at = now()"
         (tbl st "knowledge_index_states") (lit base_id) generation (lit kind) (lit index_name) (lit status)
         count (lit status) (opt_lit err) (tbl st "knowledge_index_states"))
    |> ignore
  in
  if count = 0 then (
    set_state "missing" None;
    Ok ())
  else
    let create () =
      if not (index_exists st index_name) then
        exec st
          (Printf.sprintf
             "CREATE INDEX IF NOT EXISTS %s ON %s USING bm25 ((title || ' ' || content)) WITH (text_config='english', b=0.2) WHERE knowledge_base_id = %s::uuid AND generation = %d"
             (qi index_name) (tbl st "knowledge_search_documents") (lit base_id) generation)
        |> ignore
    in
    (* A failed CREATE INDEX aborts the surrounding transaction (inside a
       sync/rebuild transaction this runs in), so run it under a savepoint:
       the failure is recorded as a named state and the caller falls back to
       the lexical scan instead of poisoning the transaction. *)
    let sp = Printf.sprintf "agentkb_bm25_%d" st.savepoints in
    st.savepoints <- st.savepoints + 1;
    let in_tx = st.tx in
    if in_tx then with_pool st (fun q -> Pgx_eio.execute_unit q ("SAVEPOINT " ^ sp));
    let release () =
      if in_tx then
        (try with_pool st (fun q -> Pgx_eio.execute_unit q ("RELEASE SAVEPOINT " ^ sp)) with _ -> ())
    in
    let rollback () =
      if in_tx then
        try
          with_pool st (fun q ->
              Pgx_eio.execute_unit q ("ROLLBACK TO SAVEPOINT " ^ sp);
              Pgx_eio.execute_unit q ("RELEASE SAVEPOINT " ^ sp))
        with _ -> ()
    in
    match create () with
    | () ->
        release ();
        set_state "ready" None;
        Ok ()
    | exception Store_sig.Pg_error m ->
        rollback ();
        set_state "failed" (Some m);
        Error (Err.make Err.Bm25_not_created ("creating bm25 index failed: " ^ m))

(** BM25 search via pg_textsearch: [to_bm25query(query, schema.index)] and
    the [<@>] distance operator; a negative distance is a match, ascending
    order is best first. On a corrupt-index error the index is rebuilt once
    ([REINDEX INDEX]) and the query retried; a missing index or missing
    bm25 support is [Bm25_not_created] so the caller falls back to the
    labelled lexical scan. *)
let search_bm25 (st : t) ~(base_id : string) ~(generation : int) ~(index_name : string) ~(query : string)
    ~(area : string) ~(limit : int) : (hit list, Err.t) result =
  match area_ok area with
  | Error e -> Error e
  | Ok area -> (
      let qualified = Printf.sprintf "%s.%s" (qi st.schema) (qi index_name) in
      let searchable = "(title || ' ' || content)" in
      let sql =
        Printf.sprintf
          "WITH query AS (SELECT to_bm25query(%s, %s) AS value) \
           SELECT path, title, content, content_hash, metadata, (%s <@> query.value)::float8 AS score \
           FROM %s CROSS JOIN query \
           WHERE knowledge_base_id = %s::uuid AND generation = %d AND area = %s AND (%s <@> query.value) < 0 \
           ORDER BY %s <@> query.value ASC LIMIT %d"
          (lit query) (lit qualified) searchable (tbl st "knowledge_search_documents") (lit base_id)
          generation (lit area) searchable searchable (max 0 limit)
      in
      let run () =
        List.map
          (fun r -> { doc = decode_doc area r; score = float_req (List.nth r 5) })
          (exec st sql)
      in
      match run () with
      | rows -> Ok rows
      | exception Store_sig.Pg_error m ->
          if is_corrupt_bm25 m && index_exists st index_name then (
            match exec st (Printf.sprintf "REINDEX INDEX %s" qualified) with
            | _ -> (
                match run () with
                | rows -> Ok rows
                | exception Store_sig.Pg_error m2 ->
                    if is_missing_bm25 m2 then
                      Error (Err.make Err.Bm25_not_created ("bm25 index not ready: " ^ m2))
                    else raise (Store_sig.Pg_error m2))
            | exception Store_sig.Pg_error m2 ->
                Error (Err.make Err.Bm25_not_created ("reindex failed: " ^ m2)))
          else if is_missing_bm25 m then Error (Err.make Err.Bm25_not_created ("bm25 index not ready: " ^ m))
          else raise (Store_sig.Pg_error m))

(** Labelled lexical fallback: contiguous case-insensitive substring match;
    score 0 exact title, 10 title prefix, 100 body. *)
let search_lexical (st : t) ~(base_id : string) ~(generation : int) ~(query : string) ~(area : string)
    ~(limit : int) : (hit list, Err.t) result =
  match area_ok area with
  | Error e -> Error e
  | Ok area ->
      let esc s =
        let b = Buffer.create (String.length s) in
        String.iter
          (fun c ->
            if c = '\\' || c = '%' || c = '_' then Buffer.add_char b '\\';
            Buffer.add_char b c)
          s;
        Buffer.contents b
      in
      let q = String.lowercase_ascii query in
      let like = lit ("%" ^ esc q ^ "%") in
      let like_prefix = lit (esc q ^ "%") in
      let sql =
        Printf.sprintf
          "SELECT path, title, content, content_hash, metadata, \
             CASE WHEN lower(title) = %s THEN 0 WHEN lower(title) LIKE %s THEN 10 ELSE 100 END::float8 AS score \
           FROM %s WHERE knowledge_base_id = %s::uuid AND generation = %d AND area = %s \
             AND (lower(title) LIKE %s OR lower(content) LIKE %s) \
           ORDER BY score ASC, title ASC, path ASC LIMIT %d"
          (lit q) like_prefix (tbl st "knowledge_search_documents") (lit base_id) generation (lit area)
          like like (max 0 limit)
      in
      Ok
        (List.map
           (fun r -> { doc = decode_doc area r; score = float_req (List.nth r 5) })
           (exec st sql))

(* ---- jobs ---- *)

let dedupe_limit (s : string) : string = if String.length s > 500 then String.sub s 0 500 else s

(** Insert, or return the open job already holding [dedupe_key]. The partial
    unique index on open jobs makes this atomic: a concurrent enqueue either
    wins the insert or reads the winner's row. *)
let enqueue_job (st : t) ~(kind : job_kind) ~(base_id : string) ~(dedupe_key : string)
    ~(payload : Yojson.Safe.t) ~(priority : int) ~(max_attempts : int) : (job, Err.t) result =
  let key = dedupe_limit dedupe_key in
  transaction st (fun st' ->
      let st = st' in
      let inserted =
        exec st
          (Printf.sprintf
             "INSERT INTO %s (kind, knowledge_base_id, dedupe_key, payload, priority, max_attempts, available_at) \
              VALUES (%s, %s, %s, %s, %d, %d, now()) \
              ON CONFLICT (dedupe_key) WHERE status IN ('queued', 'running') DO NOTHING RETURNING %s"
             (tbl st "knowledge_index_jobs") (lit (job_kind_to_sql kind))
             (if base_id = "" then "NULL" else lit base_id ^ "::uuid")
             (lit key) (json_lit payload) priority (max 1 max_attempts) job_cols)
      in
      match inserted with
      | [ r ] -> decode_job r
      | _ -> (
          match
            exec st
              (Printf.sprintf "SELECT %s FROM %s WHERE dedupe_key = %s AND status IN ('queued', 'running') LIMIT 1"
                 job_cols (tbl st "knowledge_index_jobs") (lit key))
          with
          | [ r ] -> decode_job r
          | _ -> Error (Err.make Err.Internal "enqueue_job: neither inserted nor found an open job")
          | exception Store_sig.Pg_error m when is_invalid_input m ->
              Error (Err.make Err.Bad_ref ("enqueue_job: " ^ m))))

(** Lease the next runnable job (queued and available, or running with an
    expired lease) under FOR UPDATE SKIP LOCKED. Increments [attempts]. *)
let claim_job (st : t) ~(owner : string) ~(lease_seconds : int) : (job option, Err.t) result =
  let sql =
    Printf.sprintf
      "UPDATE %s SET status = 'running', lease_owner = %s, lease_expires_at = now() + (%d * interval '1 second'), \
         heartbeat_at = now(), attempts = attempts + 1, started_at = coalesce(started_at, now()), updated_at = now() \
       WHERE id = ( \
         SELECT id FROM %s \
         WHERE ((status = 'queued' AND available_at <= now()) OR (status = 'running' AND lease_expires_at < now())) \
           AND attempts < max_attempts \
         ORDER BY priority DESC, queued_at ASC, id ASC \
         FOR UPDATE SKIP LOCKED LIMIT 1) \
       RETURNING %s"
      (tbl st "knowledge_index_jobs") (lit owner) (max 1 lease_seconds) (tbl st "knowledge_index_jobs")
      job_cols
  in
  match exec st sql with
  | [] -> Ok None
  | [ r ] -> ( match decode_job r with Ok j -> Ok (Some j) | Error e -> Error e)
  | _ -> Error (Err.make Err.Internal "claim_job returned more than one row")

let heartbeat_job (st : t) ~(id : int64) ~(owner : string) ~(lease_seconds : int)
    ~(progress : Yojson.Safe.t option) : (unit, Err.t) result =
  match
    exec st
      (Printf.sprintf
         "UPDATE %s SET lease_expires_at = now() + (%d * interval '1 second'), heartbeat_at = now(), \
            progress = coalesce(%s, progress), updated_at = now() \
          WHERE id = %Ld AND lease_owner = %s AND status = 'running' RETURNING id"
         (tbl st "knowledge_index_jobs") (max 1 lease_seconds) (opt_json progress) id (lit owner))
  with
  | [ _ ] -> Ok ()
  | _ -> Error (Err.make Err.Lease_lost (Printf.sprintf "lease on job %Ld was lost" id))

let complete_job (st : t) ~(id : int64) ~(owner : string) ~(result : Yojson.Safe.t) : (unit, Err.t) result =
  match
    exec st
      (Printf.sprintf
         "UPDATE %s SET status = 'succeeded', result = %s, error = NULL, lease_owner = NULL, \
            lease_expires_at = NULL, completed_at = now(), updated_at = now() \
          WHERE id = %Ld AND lease_owner = %s AND status = 'running' RETURNING id"
         (tbl st "knowledge_index_jobs") (json_lit result) id (lit owner))
  with
  | [ _ ] -> Ok ()
  | _ -> Error (Err.make Err.Lease_lost (Printf.sprintf "lease on job %Ld was lost" id))

(** Requeue with backoff while attempts remain, else fail with the error. *)
let fail_job (st : t) ~(id : int64) ~(owner : string) ~(error : string) ~(backoff_seconds : int) :
    (unit, Err.t) result =
  let err = if String.length error > 4000 then String.sub error 0 4000 else error in
  match
    exec st
      (Printf.sprintf
         "UPDATE %s SET \
            status = CASE WHEN attempts < max_attempts THEN 'queued' ELSE 'failed' END, \
            available_at = CASE WHEN attempts < max_attempts THEN now() + (%d * interval '1 second') ELSE available_at END, \
            completed_at = CASE WHEN attempts < max_attempts THEN NULL ELSE now() END, \
            error = %s, lease_owner = NULL, lease_expires_at = NULL, updated_at = now() \
          WHERE id = %Ld AND lease_owner = %s AND status = 'running' RETURNING id"
         (tbl st "knowledge_index_jobs") (max 0 backoff_seconds) (lit err) id (lit owner))
  with
  | [ _ ] -> Ok ()
  | _ -> Error (Err.make Err.Lease_lost (Printf.sprintf "lease on job %Ld was lost" id))

(** Give the attempt back (a deferral, e.g. no disk headroom) and requeue the
    job for [available_at]. *)
let refund_job (st : t) ~(id : int64) ~(owner : string) ~(available_at : float) : (unit, Err.t) result =
  match
    exec st
      (Printf.sprintf
         "UPDATE %s SET attempts = greatest(attempts - 1, 0), status = 'queued', available_at = %s, \
            completed_at = NULL, lease_owner = NULL, lease_expires_at = NULL, updated_at = now() \
          WHERE id = %Ld AND lease_owner = %s AND status = 'running' RETURNING id"
         (tbl st "knowledge_index_jobs") (ts_lit available_at) id (lit owner))
  with
  | [ _ ] -> Ok ()
  | _ -> Error (Err.make Err.Lease_lost (Printf.sprintf "lease on job %Ld was lost" id))

(** Settle expired leases whose attempts are spent as failed so they are
    visible rather than stuck. *)
let sweep_jobs (st : t) : (unit, Err.t) result =
  exec st
    (Printf.sprintf
       "UPDATE %s SET status = 'failed', error = coalesce(error, 'attempts exhausted with an expired lease'), \
          lease_owner = NULL, lease_expires_at = NULL, completed_at = now(), updated_at = now() \
        WHERE status = 'running' AND lease_expires_at < now() AND attempts >= max_attempts"
       (tbl st "knowledge_index_jobs"))
  |> ignore;
  Ok ()

let list_jobs (st : t) ~(limit : int) : (job list, Err.t) result =
  list_map_result decode_job
    (exec st
       (Printf.sprintf
          "SELECT %s FROM %s ORDER BY coalesce(completed_at, started_at, queued_at) DESC, id DESC LIMIT %d"
          job_cols (tbl st "knowledge_index_jobs") (max 1 limit)))

let job_counts (st : t) : ((string * int) list, Err.t) result =
  Ok
    (List.map
       (fun r -> (str (List.nth r 0), int_req (List.nth r 1)))
       (exec st
          (Printf.sprintf "SELECT status, count(*)::int FROM %s GROUP BY status ORDER BY status"
             (tbl st "knowledge_index_jobs"))))

(* ---- memory file state ---- *)

let get_memory_file (st : t) ~(path : string) : (memory_file option, Err.t) result =
  match
    exec st
      (Printf.sprintf "SELECT %s FROM %s WHERE path = %s"
         memory_file_cols (tbl st "knowledge_memory_files") (lit path))
  with
  | [ r ] -> Ok (Some (decode_memory_file r))
  | _ -> Ok None

let put_memory_file (st : t) (m : memory_file) : (unit, Err.t) result =
  let sql =
    Printf.sprintf
      "INSERT INTO %s (path, engine, format_version, mtime_ms, size_bytes, thread_id, knowledge_base_id, turn_count, status) \
       VALUES (%s, %s, %s, %Ld, %Ld, %s, %s, %d, %s) \
       ON CONFLICT (path) DO UPDATE SET engine = EXCLUDED.engine, format_version = EXCLUDED.format_version, \
         mtime_ms = EXCLUDED.mtime_ms, size_bytes = EXCLUDED.size_bytes, thread_id = EXCLUDED.thread_id, \
         knowledge_base_id = EXCLUDED.knowledge_base_id, turn_count = EXCLUDED.turn_count, \
         status = EXCLUDED.status, indexed_at = now()"
      (tbl st "knowledge_memory_files") (lit m.path) (lit m.engine) (lit m.format_version) m.mtime_ms
      m.size_bytes (opt_lit m.thread_id)
      (match m.base_id with None -> "NULL" | Some s -> lit s ^ "::uuid")
      m.turn_count (lit m.status)
  in
  try
    exec st sql |> ignore;
    Ok ()
  with Store_sig.Pg_error msg when is_invalid_input msg ->
    Error (Err.make Err.Bad_ref ("invalid memory file: " ^ msg))

let list_memory_files (st : t) ~(engine : string) : (memory_file list, Err.t) result =
  Ok
    (List.map decode_memory_file
       (exec st
          (Printf.sprintf "SELECT %s FROM %s WHERE engine = %s ORDER BY path"
             memory_file_cols (tbl st "knowledge_memory_files") (lit engine))))

(* ---- principals, tokens, grants ---- *)

let upsert_principal (st : t) (p : principal) : (unit, Err.t) result =
  let sql =
    Printf.sprintf
      "INSERT INTO %s (id, kind, unix_uid, agentos_agent_id, role) VALUES (%s, %s, %s, %s, %s) \
       ON CONFLICT (id) DO UPDATE SET kind = EXCLUDED.kind, unix_uid = EXCLUDED.unix_uid, \
         agentos_agent_id = EXCLUDED.agentos_agent_id, role = EXCLUDED.role, updated_at = now()"
      (tbl st "knowledge_principal") (lit p.principal_id) (lit (principal_kind_to_sql p.kind))
      (opt_int p.unix_uid) (opt_lit p.agentos_agent_id) (opt_lit p.role)
  in
  exec st sql |> ignore;
  Ok ()

let get_principal (st : t) (id : string) : (principal option, Err.t) result =
  match
    exec st
      (Printf.sprintf "SELECT %s FROM %s WHERE id = %s" principal_cols (tbl st "knowledge_principal") (lit id))
  with
  | [ r ] -> ( match decode_principal r with Ok p -> Ok (Some p) | Error e -> Error e)
  | _ -> Ok None

let insert_token (st : t) (tk : token) : (unit, Err.t) result =
  let sql =
    Printf.sprintf
      "INSERT INTO %s (id, token_hash, principal_id, capabilities, project_scope, memory_owner, expires_at, revoked_at) \
       VALUES (%s::uuid, %s, %s, %s, %s, %s, %s, %s)"
      (tbl st "knowledge_token") (lit tk.token_id) (lit tk.token_hash) (lit tk.principal_id)
      (text_array_lit (List.map cap_to_sql tk.capabilities))
      (match tk.project_scope with None -> "NULL" | Some l -> text_array_lit l)
      (opt_lit tk.memory_owner) (opt_ts tk.expires_at) (opt_ts tk.revoked_at)
  in
  try
    exec st sql |> ignore;
    Ok ()
  with
  | Store_sig.Pg_error m when is_unique m -> Error (Err.make Err.Conflict ("token already exists: " ^ m))
  | Store_sig.Pg_error m when is_invalid_input m -> Error (Err.make Err.Bad_ref ("invalid token: " ^ m))

let find_token (st : t) ~(token_hash : string) : (token option, Err.t) result =
  match
    exec st
      (Printf.sprintf "SELECT %s FROM %s WHERE token_hash = %s"
         token_cols (tbl st "knowledge_token") (lit token_hash))
  with
  | [ r ] -> ( match decode_token r with Ok tk -> Ok (Some tk) | Error e -> Error e)
  | _ -> Ok None

let revoke_token (st : t) ~(token_id : string) : (unit, Err.t) result =
  match
    try
      exec st
        (Printf.sprintf "UPDATE %s SET revoked_at = coalesce(revoked_at, now()), updated_at = now() WHERE id = %s::uuid RETURNING id"
           (tbl st "knowledge_token") (lit token_id))
    with Store_sig.Pg_error m when is_invalid_input m -> []
  with
  | [ _ ] -> Ok ()
  | _ -> Error (Err.make Err.Unknown_key ("token not found: " ^ token_id))

let touch_token (st : t) ~(token_id : string) : (unit, Err.t) result =
  match
    try
      exec st
        (Printf.sprintf "UPDATE %s SET last_used_at = now(), updated_at = now() WHERE id = %s::uuid RETURNING id"
           (tbl st "knowledge_token") (lit token_id))
    with Store_sig.Pg_error m when is_invalid_input m -> []
  with
  | [ _ ] -> Ok ()
  | _ -> Error (Err.make Err.Unknown_key ("token not found: " ^ token_id))

let grant_memory (st : t) ~(principal_id : string) ~(project_id : string) ~(granted_by : string) :
    (unit, Err.t) result =
  let sql =
    Printf.sprintf
      "INSERT INTO %s (principal_id, project_id, granted_by) VALUES (%s, %s::uuid, %s) \
       ON CONFLICT (principal_id, project_id) DO NOTHING"
      (tbl st "knowledge_memory_grant") (lit principal_id) (lit project_id) (lit granted_by)
  in
  try
    exec st sql |> ignore;
    Ok ()
  with Store_sig.Pg_error m when is_invalid_input m -> Error (Err.make Err.Unknown_project ("invalid project: " ^ m))

let revoke_memory_grant (st : t) ~(principal_id : string) ~(project_id : string) : (unit, Err.t) result =
  try
    exec st
      (Printf.sprintf "DELETE FROM %s WHERE principal_id = %s AND project_id = %s::uuid"
         (tbl st "knowledge_memory_grant") (lit principal_id) (lit project_id))
    |> ignore;
    Ok ()
  with Store_sig.Pg_error m when is_invalid_input m -> Error (Err.make Err.Unknown_project ("invalid project: " ^ m))

let has_memory_grant (st : t) ~(principal_id : string) ~(project_id : string) : (bool, Err.t) result =
  try
    Ok
      (exec st
         (Printf.sprintf "SELECT 1 FROM %s WHERE principal_id = %s AND project_id = %s::uuid"
            (tbl st "knowledge_memory_grant") (lit principal_id) (lit project_id))
      <> [])
  with Store_sig.Pg_error m when is_invalid_input m -> Error (Err.make Err.Unknown_project ("invalid project: " ^ m))

(* ---- lifecycle ---- *)

let connect ~net ~sw ~database_url ~schema ~pool_size : t =
  let pool = Pool.create ~net ~sw ~database_url ~size:pool_size ~statement_timeout:"300s" in
  { pool; schema; tx = false; tx_conn = None; savepoints = 0 }

let with_tx (st : t) (f : t -> ('a, Err.t) result) : ('a, Err.t) result = transaction st (fun st' -> f st')

let close (st : t) : unit = Pool.close st.pool
