(** The storage contract. The HTTP handlers, search, generations and jobs code
    are written against [Store.S]; the fake and the PostgreSQL implementation
    both pass the same contract suite.

    Record types are the shared vocabulary between the pure core, the store
    and the service. They are defined here so every module depends only on
    this file. *)

type base_class = Library | Memory

type generation_status =
  | Building
  | Validating
  | Active
  | Retired
  | Failed

type generation = {
  base_id : string;
  generation : int;
  status : generation_status;
  extractor_version : string;
  processor_version : string;
  config_hash : string;
  source_revision : string option;
  service_version : string;
  content_root : string option;
  counts : Yojson.Safe.t;
  validation : Yojson.Safe.t option;
  started_at : float option;
  completed_at : float option;
  activated_at : float option;
  retired_at : float option;
}

type base = {
  id : string;
  name : string;
  class_ : base_class;
  project_id : string option;
  owner_principal : string option;
  source_mode : string;      (* "git" | "session" *)
  boundary_type : string;    (* "shared" | "personal" *)
  source_config : Yojson.Safe.t;
  source_last_revision : string option;
  source_status : string;
  active_generation : int option;
  created_at : float;
  removed_at : float option;
}

type project = {
  id : string;
  slug : string;
  root_path : string;
  git_common_dir : string option;
  default_branch : string option;
  docs_path : string option;
  whole_repo : bool;
  owner_principal : string;
  removed_at : float option;
}

type page = {
  path : string;
  title : string;
  content : string;
  content_hash : string;
  metadata : Yojson.Safe.t;
}

type turn_doc = {
  path : string;             (* threads/<threadId>/turn-<n> *)
  title : string;
  content : string;          (* "## Request\n\n…\n\n## Response\n\n…\n" *)
  content_hash : string;
  metadata : Yojson.Safe.t;  (* threadId, index, engine, origin, model, … *)
}

type search_doc = {
  area : string;             (* "pages" | "turns" *)
  path : string;
  title : string;
  content : string;
  content_hash : string;
  metadata : Yojson.Safe.t;
}

type hit = {
  doc : search_doc;
  score : float;
}

type concept = {
  concept_id : string;
  path : string;
  type_ : string;
  title : string;
  description : string option;
  resource : string option;
  tags : string list;
  frontmatter : Yojson.Safe.t;
  body : string;
  content_hash : string;
}

type edge = {
  source_concept_id : string;
  source_path : string;
  edge_type : string;
  target_concept_id : string option;
  target_path : string option;
  target_resource : string option;
  label : string option;
  metadata : Yojson.Safe.t;
}

type link = {
  source_path : string;
  ordinal : int;
  kind : string;
  raw : string;
  label : string option;
  target : string option;
  target_knowledge_base : string option;
  target_path : string option;
  target_ref : string option;
  anchor : string option;
  line : int;
  context : string option;
  resolved_exists : bool;
  resolved_anchor_exists : bool;
}

type hypertext_doc = {
  path : string;
  processor_version : string;
  title : string;
  content_hash : string;
  byte_length : int;
  word_count : int;
  heading_count : int;
  headings : Yojson.Safe.t;
}

type phrase_candidate = {
  path : string;
  content_hash : string;
  extractor_version : string;
  phrase : string;
  normalized_phrase : string;
  concept_key : string;
  score : float;
  frequency : int;
  word_count : int;
}

type snapshot = {
  extractor_version : string;
  config_hash : string;
  content_revision : string option;
  status : string;
  catalog : Yojson.Safe.t;
  top_concepts : Yojson.Safe.t;
  concept_map : Yojson.Safe.t;
  clusters : Yojson.Safe.t;
  entrypoints : Yojson.Safe.t;
}

type ledger_row = {
  address : string;
  knowledge_base : string;
  path : string;
  anchor : string option;
  unit : string;             (* "page" | "section" | "turn" *)
  first_revision : string option;
  last_revision : string option;
  git_object : string option;
  first_seen_at : float;
  last_seen_at : float;
}

type job_kind = Rebuild | Retire | Memory_sync | Sync

type job_status = Queued | Running | Succeeded | Failed

type job = {
  id : int64;
  kind : job_kind;
  base_id : string;
  status : job_status;
  priority : int;
  dedupe_key : string;
  payload : Yojson.Safe.t;
  progress : Yojson.Safe.t option;
  result : Yojson.Safe.t option;
  attempts : int;
  max_attempts : int;
  lease_owner : string option;
  lease_expires_at : float option;
  available_at : float;
  created_at : float;
}

type memory_file = {
  path : string;             (* source key: "<engine>:<file>" *)
  engine : string;
  format_version : string;
  mtime_ms : int64;
  size_bytes : int64;
  thread_id : string option;
  base_id : string option;
  turn_count : int;
  status : string;           (* indexed | empty | invalid | failed | unmapped *)
}

type principal_kind = Human | Agent | Service | Cell

type principal = {
  principal_id : string;     (* human:<user> | agent:<id> | service:<name> | cell:<id> *)
  kind : principal_kind;
  unix_uid : int option;
  agentos_agent_id : string option;
  role : string option;
}

type capability =
  | Read
  | Memory
  | Admin_register
  | Admin_tokens
  | Admin_memory
  | Admin

type token = {
  token_id : string;
  token_hash : string;
  principal_id : string;
  capabilities : capability list;
  project_scope : string list option;
  memory_owner : string option;
  expires_at : float option;
  revoked_at : float option;
}

exception Pg_error of string

(** The contract. Every operation returns [Err.t] on failure; nothing raises
    except an invariant violation. *)
module type S = sig
  type t

  val with_tx : t -> (t -> ('a, Err.t) result) -> ('a, Err.t) result
  val close : t -> unit

  (* ---- schema ---- *)
  val schema_version : t -> (int, Err.t) result
  val migrate : t -> (int, Err.t) result

  (* ---- projects ---- *)
  val add_project : t -> project -> (project, Err.t) result
  val get_project : t -> string -> (project, Err.t) result  (* by id or slug *)
  val list_projects : t -> (project list, Err.t) result
  val remove_project : t -> string -> (project, Err.t) result

  (* ---- bases ---- *)
  val ensure_base : t -> base -> (base, Err.t) result
  val get_base : t -> string -> (base, Err.t) result         (* by name *)
  val get_base_by_id : t -> string -> (base, Err.t) result
  val list_bases : t -> (base list, Err.t) result
  val set_active_generation : t -> base_id:string -> int -> (unit, Err.t) result
  val set_source_revision : t -> base_id:string -> string -> (unit, Err.t) result
  (* mark_source_synced: marks a memory base's source as synced
     (source_status = "synced", source_last_synced_at = now();
     source_last_revision stays null). *)
  val mark_source_synced : t -> base_id:string -> (unit, Err.t) result
  (* remove_base: retires a base by name or id (removed_at = now(),
     source_status = "removed"). Removed bases are hidden from lists and
     denied for reads; their rows and content ledger stay. *)
  val remove_base : t -> string -> (base, Err.t) result

  (* ---- generations ---- *)
  val create_generation : t -> generation -> (generation, Err.t) result
  val get_generation : t -> base_id:string -> int -> (generation, Err.t) result
  val list_generations : t -> base_id:string -> (generation list, Err.t) result
  val update_generation :
    t -> base_id:string -> int -> status:generation_status ->
    counts:Yojson.Safe.t option -> validation:Yojson.Safe.t option ->
    content_root:string option -> source_revision:string option -> (unit, Err.t) result
  (* atomic: validates status/revision, moves active → retired, sets pointer *)
  val swap_generation :
    t -> base_id:string -> new_generation:int -> expected_active:int option ->
    expected_revision:string option -> (unit, Err.t) result
  val drop_generation_rows : t -> base_id:string -> int -> limit:int -> (int, Err.t) result
  val delete_generation : t -> base_id:string -> int -> (unit, Err.t) result

  (* ---- derived rows (generation-scoped) ---- *)
  val upsert_page : t -> base_id:string -> generation:int -> page -> (unit, Err.t) result
  val upsert_turn : t -> base_id:string -> generation:int -> turn_doc -> (unit, Err.t) result
  val delete_path : t -> base_id:string -> generation:int -> path:string -> (unit, Err.t) result
  val list_paths : t -> base_id:string -> generation:int -> (string list, Err.t) result
  val get_doc : t -> base_id:string -> generation:int -> area:string -> path:string ->
    (search_doc, Err.t) result
  val list_docs_under : t -> base_id:string -> generation:int -> area:string -> prefix:string ->
    (search_doc list, Err.t) result
  val page_count : t -> base_id:string -> generation:int -> (int, Err.t) result

  val replace_concepts : t -> base_id:string -> generation:int ->
    concepts:concept list -> edges:edge list -> (unit, Err.t) result
  val list_concepts : t -> base_id:string -> generation:int -> (concept list, Err.t) result
  val list_edges : t -> base_id:string -> generation:int -> (edge list, Err.t) result

  val replace_hypertext : t -> base_id:string -> generation:int ->
    docs:hypertext_doc list -> links:link list -> (unit, Err.t) result
  val list_hypertext_docs : t -> base_id:string -> generation:int ->
    (hypertext_doc list, Err.t) result
  val list_links_from : t -> base_id:string -> generation:int -> path:string ->
    (link list, Err.t) result
  val list_links_to : t -> base_id:string -> generation:int -> target_path:string ->
    (link list, Err.t) result
  val list_unresolved_links : t -> base_id:string -> generation:int ->
    (link list, Err.t) result

  val replace_phrases : t -> base_id:string -> generation:int ->
    extractor_version:string -> path:string -> phrase_candidate list -> (unit, Err.t) result
  val list_phrases : t -> base_id:string -> generation:int -> extractor_version:string ->
    (phrase_candidate list, Err.t) result
  val get_snapshot : t -> base_id:string -> generation:int -> (snapshot option, Err.t) result
  val put_snapshot : t -> base_id:string -> generation:int -> snapshot -> (unit, Err.t) result

  (* ---- content ledger (never generation-scoped) ---- *)
  val record_ledger : t -> ledger_row -> (unit, Err.t) result
  val lookup_ledger : t -> address:string -> (ledger_row list, Err.t) result

  (* ---- search ---- *)
  val search_bm25 : t -> base_id:string -> generation:int -> index_name:string ->
    query:string -> area:string -> limit:int -> (hit list, Err.t) result
  val search_lexical : t -> base_id:string -> generation:int ->
    query:string -> area:string -> limit:int -> (hit list, Err.t) result
  val ensure_bm25_index : t -> base_id:string -> generation:int -> index_name:string ->
    (unit, Err.t) result
  val bm25_index_ready : t -> base_id:string -> generation:int -> index_name:string ->
    (bool, Err.t) result

  (* ---- jobs ---- *)
  val enqueue_job : t -> kind:job_kind -> base_id:string -> dedupe_key:string ->
    payload:Yojson.Safe.t -> priority:int -> max_attempts:int -> (job, Err.t) result
  val claim_job : t -> owner:string -> lease_seconds:int -> (job option, Err.t) result
  val heartbeat_job : t -> id:int64 -> owner:string -> lease_seconds:int ->
    progress:Yojson.Safe.t option -> (unit, Err.t) result
  val complete_job : t -> id:int64 -> owner:string -> result:Yojson.Safe.t -> (unit, Err.t) result
  val fail_job : t -> id:int64 -> owner:string -> error:string -> backoff_seconds:int ->
    (unit, Err.t) result
  val refund_job : t -> id:int64 -> owner:string -> available_at:float -> (unit, Err.t) result
  val sweep_jobs : t -> (unit, Err.t) result
  val list_jobs : t -> limit:int -> (job list, Err.t) result
  val job_counts : t -> ((string * int) list, Err.t) result

  (* ---- memory file state ---- *)
  val get_memory_file : t -> path:string -> (memory_file option, Err.t) result
  val put_memory_file : t -> memory_file -> (unit, Err.t) result
  val list_memory_files : t -> engine:string -> (memory_file list, Err.t) result

  (* ---- principals and tokens ---- *)
  val upsert_principal : t -> principal -> (unit, Err.t) result
  val get_principal : t -> string -> (principal option, Err.t) result
  val insert_token : t -> token -> (unit, Err.t) result
  val find_token : t -> token_hash:string -> (token option, Err.t) result
  val revoke_token : t -> token_id:string -> (unit, Err.t) result
  val touch_token : t -> token_id:string -> (unit, Err.t) result
  val grant_memory : t -> principal_id:string -> project_id:string -> granted_by:string ->
    (unit, Err.t) result
  val revoke_memory_grant : t -> principal_id:string -> project_id:string -> (unit, Err.t) result
  val has_memory_grant : t -> principal_id:string -> project_id:string -> (bool, Err.t) result
end

(** Normalise a [list_docs_under] path prefix: strip trailing slashes so
    [dir/] and [dir] mean the same prefix (and never produce [dir//]).
    Empty string means all documents. *)
let normalize_prefix (prefix : string) : string =
  let n = ref (String.length prefix) in
  while !n > 0 && prefix.[!n - 1] = '/' do
    decr n
  done;
  if !n = String.length prefix then prefix else String.sub prefix 0 !n
