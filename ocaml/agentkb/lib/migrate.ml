(** Embedded schema migrations. Fresh v1 = the consolidated Decodex v4 table
    set (15 [knowledge_*] tables, generation columns, v3 unique keys) plus the
    OS additions (project registry, principals, tokens, memory grants, source
    roots, remotes). Every statement is idempotent ([IF NOT EXISTS]); the
    whole list runs inside one transaction under a per-schema advisory lock.

    The tables keep Decodex names and columns. OS-specific foreign keys use
    [ON DELETE SET NULL] / [ON DELETE CASCADE] so the registry tables and the
    knowledge tables can be written in any order. *)

type step = { version : int; statements : string list }

let supported_version = Version.schema_version

(** Quote a PostgreSQL identifier (double quotes, doubled inside). *)
let qi (name : string) : string = "\"" ^ String.concat "\"\"" (String.split_on_char '"' name) ^ "\""

(** Schema-qualified, quoted table name. *)
let tbl ~schema (name : string) : string = qi schema ^ "." ^ qi name

let schema_literal (schema : string) : string = "'" ^ String.concat "''" (String.split_on_char '\'' schema) ^ "'"

(** Advisory lock key for schema DDL (hashtextextended, seed 0). *)
let schema_lock_key ~schema : string = "agentos-knowledge-migrate:" ^ schema

(** Per-base advisory lock key for the generation swap. *)
let base_lock_key (base_id : string) : string = "agentos-knowledge:" ^ base_id

let stamp_sql schema =
  Printf.sprintf
    "INSERT INTO %s (key, value, updated_at) VALUES ('schema_version', '%d', now()) \
     ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = now()"
    (tbl ~schema "schema_meta")
    supported_version

let created_by_sql schema =
  Printf.sprintf
    "INSERT INTO %s (key, value) VALUES ('created_by', 'agentkb'), ('created_at', now()::text) \
     ON CONFLICT (key) DO NOTHING"
    (tbl ~schema "schema_meta")

let v1_statements (schema : string) : string list =
  let t name = tbl ~schema name in
  let i name = qi name in
  let lit = schema_literal schema in
  let stamps =
    "\"created_at\" timestamptz DEFAULT now() NOT NULL, \"updated_at\" timestamptz DEFAULT now() NOT NULL"
  in
  let gen = "\"generation\" integer NOT NULL" in
  let no_generation_check table =
    Printf.sprintf
      "DO $$ BEGIN IF EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = %s \
       AND table_name = '%s' AND column_name = 'generation') THEN RAISE EXCEPTION \
       'table %s must not have a generation column'; END IF; END $$"
      lit table table
  in
  [
    (* ---- schema_meta ---- *)
    Printf.sprintf
      "CREATE TABLE IF NOT EXISTS %s (\"key\" text PRIMARY KEY, \"value\" text NOT NULL, \
       \"updated_at\" timestamptz DEFAULT now() NOT NULL)"
      (t "schema_meta");
    (* ---- OS registry tables ---- *)
    Printf.sprintf
      "CREATE TABLE IF NOT EXISTS %s (\"id\" uuid PRIMARY KEY, \"slug\" text NOT NULL UNIQUE, \
       \"root_path\" text NOT NULL, \"git_common_dir\" text, \"default_branch\" text, \
       \"docs_path\" text, \"whole_repo\" boolean DEFAULT false NOT NULL, \
       \"owner_principal\" text NOT NULL, \"removed_at\" timestamptz, %s)"
      (t "knowledge_project") stamps;
    Printf.sprintf
      "CREATE TABLE IF NOT EXISTS %s (\"id\" text PRIMARY KEY, \"kind\" text NOT NULL, \
       \"unix_uid\" integer, \"agentos_agent_id\" text, \"role\" text, %s)"
      (t "knowledge_principal") stamps;
    Printf.sprintf
      "CREATE TABLE IF NOT EXISTS %s (\"id\" uuid PRIMARY KEY, \"token_hash\" text NOT NULL UNIQUE, \
       \"principal_id\" text NOT NULL, \"capabilities\" text[] DEFAULT '{}'::text[] NOT NULL, \
       \"project_scope\" text[], \"memory_owner\" text, \"expires_at\" timestamptz, \
       \"revoked_at\" timestamptz, \"created_by\" text, \"last_used_at\" timestamptz, %s)"
      (t "knowledge_token") stamps;
    Printf.sprintf
      "CREATE INDEX IF NOT EXISTS %s ON %s USING btree (\"principal_id\")"
      (i "idx_knowledge_token_principal") (t "knowledge_token");
    Printf.sprintf
      "CREATE TABLE IF NOT EXISTS %s (\"principal_id\" text NOT NULL, \"project_id\" uuid NOT NULL, \
       \"granted_by\" text NOT NULL, \"granted_at\" timestamptz DEFAULT now() NOT NULL, \
       PRIMARY KEY (\"principal_id\", \"project_id\"))"
      (t "knowledge_memory_grant");
    Printf.sprintf
      "CREATE TABLE IF NOT EXISTS %s (\"id\" uuid PRIMARY KEY, \"adapter\" text NOT NULL, \
       \"path\" text NOT NULL, \"enabled\" boolean DEFAULT true NOT NULL, \"retention_days\" integer, %s)"
      (t "knowledge_source_root") stamps;
    Printf.sprintf
      "CREATE UNIQUE INDEX IF NOT EXISTS %s ON %s USING btree (\"adapter\", \"path\")"
      (i "uq_knowledge_source_root_adapter_path") (t "knowledge_source_root");
    Printf.sprintf
      "CREATE TABLE IF NOT EXISTS %s (\"id\" uuid PRIMARY KEY, \"label\" text NOT NULL, \
       \"api_url\" text NOT NULL, \"credential_ref\" text, %s)"
      (t "knowledge_remote") stamps;
    (* ---- knowledge_bases (v2 + OS columns) ---- *)
    Printf.sprintf
      "CREATE TABLE IF NOT EXISTS %s (\"id\" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL, \
       \"name\" text NOT NULL UNIQUE, \"description\" text DEFAULT '' NOT NULL, \
       \"scope_type\" text DEFAULT 'project' NOT NULL, \"boundary_type\" text DEFAULT 'shared' NOT NULL, \
       \"source_mode\" text DEFAULT 'git' NOT NULL, \"source_config\" jsonb DEFAULT '{}'::jsonb NOT NULL, \
       \"source_status\" text DEFAULT 'pending' NOT NULL, \"source_last_revision\" text, \
       \"source_last_synced_at\" timestamptz, \"source_last_error\" text, \
       \"active_generation\" integer, \
       \"project_id\" uuid REFERENCES %s (\"id\") ON DELETE SET NULL, \
       \"class\" text DEFAULT 'knowledge' NOT NULL, \"owner_principal\" text, \"removed_at\" timestamptz, %s)"
      (t "knowledge_bases") (t "knowledge_project") stamps;
    (* ---- derived, generation-scoped tables ---- *)
    Printf.sprintf
      "CREATE TABLE IF NOT EXISTS %s (\"id\" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL, \
       \"knowledge_base_id\" uuid NOT NULL, %s, \"area\" text DEFAULT 'pages' NOT NULL, \
       \"path\" text NOT NULL, \"title\" text NOT NULL, \"content\" text NOT NULL, \
       \"content_hash\" text NOT NULL, \"metadata\" jsonb DEFAULT '{}'::jsonb NOT NULL, \
       \"source_updated_at\" timestamptz, \"indexed_at\" timestamptz DEFAULT now() NOT NULL, %s, \
       CONSTRAINT \"uq_knowledge_search_documents_kb_gen_area_path\" UNIQUE (\"knowledge_base_id\", \"generation\", \"area\", \"path\"))"
      (t "knowledge_search_documents") gen stamps;
    Printf.sprintf
      "CREATE INDEX IF NOT EXISTS %s ON %s USING btree (\"knowledge_base_id\", \"generation\", \"area\", \"path\")"
      (i "idx_knowledge_search_documents_kb_gen") (t "knowledge_search_documents");
    Printf.sprintf
      "CREATE TABLE IF NOT EXISTS %s (\"id\" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL, \
       \"knowledge_base_id\" uuid NOT NULL, %s, \"index_kind\" text NOT NULL, \"index_name\" text NOT NULL, \
       \"status\" text DEFAULT 'missing' NOT NULL, \"content_revision\" text, \
       \"document_count\" integer DEFAULT 0 NOT NULL, \"last_built_at\" timestamptz, \"last_error\" text, \
       \"metadata\" jsonb DEFAULT '{}'::jsonb NOT NULL, %s, \
       CONSTRAINT \"uq_knowledge_index_states_kb_gen_kind\" UNIQUE (\"knowledge_base_id\", \"generation\", \"index_kind\"))"
      (t "knowledge_index_states") gen stamps;
    Printf.sprintf
      "CREATE TABLE IF NOT EXISTS %s (\"id\" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL, \
       \"knowledge_base_id\" uuid NOT NULL, %s, \"concept_id\" text NOT NULL, \"path\" text NOT NULL, \
       \"type\" text NOT NULL, \"title\" text NOT NULL, \"description\" text, \"resource\" text, \
       \"tags\" jsonb DEFAULT '[]'::jsonb NOT NULL, \"frontmatter\" jsonb DEFAULT '{}'::jsonb NOT NULL, \
       \"body\" text NOT NULL, \"content_hash\" text NOT NULL, \"source_updated_at\" timestamptz, \
       \"materialized_at\" timestamptz DEFAULT now() NOT NULL, %s, \
       CONSTRAINT \"uq_knowledge_concepts_kb_gen_concept\" UNIQUE (\"knowledge_base_id\", \"generation\", \"concept_id\"), \
       CONSTRAINT \"uq_knowledge_concepts_kb_gen_path\" UNIQUE (\"knowledge_base_id\", \"generation\", \"path\"))"
      (t "knowledge_concepts") gen stamps;
    Printf.sprintf
      "CREATE INDEX IF NOT EXISTS %s ON %s USING btree (\"knowledge_base_id\", \"generation\", \"type\")"
      (i "idx_knowledge_concepts_type") (t "knowledge_concepts");
    Printf.sprintf
      "CREATE TABLE IF NOT EXISTS %s (\"id\" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL, \
       \"knowledge_base_id\" uuid NOT NULL, %s, \"source_concept_id\" text NOT NULL, \"source_path\" text NOT NULL, \
       \"edge_type\" text NOT NULL, \"target_concept_id\" text, \"target_path\" text, \"target_resource\" text, \
       \"label\" text, \"metadata\" jsonb DEFAULT '{}'::jsonb NOT NULL, %s)"
      (t "knowledge_edges") gen stamps;
    Printf.sprintf
      "CREATE INDEX IF NOT EXISTS %s ON %s USING btree (\"knowledge_base_id\", \"generation\", \"source_concept_id\")"
      (i "idx_knowledge_edges_kb_gen_source") (t "knowledge_edges");
    Printf.sprintf
      "CREATE INDEX IF NOT EXISTS %s ON %s USING btree (\"knowledge_base_id\", \"generation\", \"target_concept_id\")"
      (i "idx_knowledge_edges_target") (t "knowledge_edges");
    Printf.sprintf
      "CREATE TABLE IF NOT EXISTS %s (\"id\" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL, \
       \"knowledge_base_id\" uuid NOT NULL, %s, \"path\" text NOT NULL, \"source_kind\" text NOT NULL, \
       \"source_revision\" text, \"content_hash\" text NOT NULL, \"size_bytes\" integer DEFAULT 0 NOT NULL, \
       \"modified_at\" timestamptz, \"indexed_at\" timestamptz, \"deleted_at\" timestamptz, \
       \"metadata\" jsonb DEFAULT '{}'::jsonb NOT NULL, %s, \
       CONSTRAINT \"uq_knowledge_source_files_kb_gen_path_kind\" UNIQUE (\"knowledge_base_id\", \"generation\", \"path\", \"source_kind\"))"
      (t "knowledge_source_files") gen stamps;
    Printf.sprintf
      "CREATE TABLE IF NOT EXISTS %s (\"id\" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL, \
       \"knowledge_base_id\" uuid NOT NULL, %s, \"source_mode\" text NOT NULL, \
       \"source_revision_before\" text, \"source_revision_after\" text, \"trigger_kind\" text NOT NULL, \
       \"status\" text DEFAULT 'pending' NOT NULL, \"changed_count\" integer DEFAULT 0 NOT NULL, \
       \"deleted_count\" integer DEFAULT 0 NOT NULL, \"unchanged_count\" integer DEFAULT 0 NOT NULL, \
       \"error_message\" text, \"started_at\" timestamptz DEFAULT now() NOT NULL, \"completed_at\" timestamptz, \
       \"created_by_principal\" text, \"metadata\" jsonb DEFAULT '{}'::jsonb NOT NULL, %s)"
      (t "knowledge_source_sync_runs") gen stamps;
    Printf.sprintf
      "CREATE INDEX IF NOT EXISTS %s ON %s USING btree (\"knowledge_base_id\", \"generation\", \"started_at\")"
      (i "idx_knowledge_source_sync_runs_kb") (t "knowledge_source_sync_runs");
    Printf.sprintf
      "CREATE TABLE IF NOT EXISTS %s (\"id\" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL, \
       \"knowledge_base_id\" uuid NOT NULL, %s, \"path\" text NOT NULL, \"content_hash\" text NOT NULL, \
       \"extractor_version\" text NOT NULL, \"phrase\" text NOT NULL, \"normalized_phrase\" text NOT NULL, \
       \"concept_key\" text NOT NULL, \"score\" double precision NOT NULL, \"frequency\" integer NOT NULL, \
       \"word_count\" integer NOT NULL, \"metadata\" jsonb DEFAULT '{}'::jsonb NOT NULL, \
       \"extracted_at\" timestamptz DEFAULT now() NOT NULL, %s, \
       CONSTRAINT \"uq_knowledge_phrase_candidates_kb_gen_path_extractor_phrase\" \
         UNIQUE (\"knowledge_base_id\", \"generation\", \"path\", \"extractor_version\", \"normalized_phrase\"))"
      (t "knowledge_phrase_candidates") gen stamps;
    Printf.sprintf
      "CREATE INDEX IF NOT EXISTS %s ON %s USING btree (\"knowledge_base_id\", \"generation\", \"extractor_version\")"
      (i "idx_knowledge_phrase_candidates_kb_gen") (t "knowledge_phrase_candidates");
    Printf.sprintf
      "CREATE TABLE IF NOT EXISTS %s (\"id\" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL, \
       \"knowledge_base_id\" uuid NOT NULL, %s, \"extractor_version\" text NOT NULL, \
       \"config_hash\" text NOT NULL, \"content_revision\" text, \"status\" text DEFAULT 'building' NOT NULL, \
       \"catalog\" jsonb DEFAULT '[]'::jsonb NOT NULL, \"top_concepts\" jsonb DEFAULT '[]'::jsonb NOT NULL, \
       \"concept_map\" jsonb DEFAULT '{\"concepts\":[],\"edges\":[]}'::jsonb NOT NULL, \
       \"clusters\" jsonb DEFAULT '[]'::jsonb NOT NULL, \"entrypoints\" jsonb DEFAULT '[]'::jsonb NOT NULL, \
       \"metadata\" jsonb DEFAULT '{}'::jsonb NOT NULL, \"generated_at\" timestamptz DEFAULT now() NOT NULL, \
       \"last_error\" text, %s, \
       CONSTRAINT \"uq_knowledge_discovery_snapshots_kb_gen_extractor_config\" \
         UNIQUE (\"knowledge_base_id\", \"generation\", \"extractor_version\", \"config_hash\"))"
      (t "knowledge_discovery_snapshots") gen stamps;
    Printf.sprintf
      "CREATE TABLE IF NOT EXISTS %s (\"id\" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL, \
       \"knowledge_base_id\" uuid NOT NULL, %s, \"path\" text NOT NULL, \"processor_version\" text NOT NULL, \
       \"title\" text, \"content_hash\" text NOT NULL, \"byte_length\" integer DEFAULT 0 NOT NULL, \
       \"word_count\" integer DEFAULT 0 NOT NULL, \"heading_count\" integer DEFAULT 0 NOT NULL, \
       \"headings\" jsonb DEFAULT '[]'::jsonb NOT NULL, \"metadata\" jsonb DEFAULT '{}'::jsonb NOT NULL, \
       \"source_updated_at\" timestamptz, \"indexed_at\" timestamptz DEFAULT now() NOT NULL, %s, \
       CONSTRAINT \"uq_knowledge_hypertext_documents_kb_gen_path_version\" \
         UNIQUE (\"knowledge_base_id\", \"generation\", \"path\", \"processor_version\"))"
      (t "knowledge_hypertext_documents") gen stamps;
    Printf.sprintf
      "CREATE TABLE IF NOT EXISTS %s (\"id\" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL, \
       \"knowledge_base_id\" uuid NOT NULL, %s, \"source_path\" text NOT NULL, \"processor_version\" text NOT NULL, \
       \"ordinal\" integer NOT NULL, \"kind\" text NOT NULL, \"raw\" text NOT NULL, \"label\" text, \
       \"target\" text, \"target_knowledge_base\" text, \"target_path\" text, \"target_ref\" text, \
       \"anchor\" text, \"line\" integer DEFAULT 0 NOT NULL, \"context\" text, \
       \"resolved_exists\" boolean, \"resolved_anchor_exists\" boolean, \
       \"metadata\" jsonb DEFAULT '{}'::jsonb NOT NULL, %s, \
       CONSTRAINT \"uq_knowledge_hypertext_links_kb_gen_source_version_ordinal\" \
         UNIQUE (\"knowledge_base_id\", \"generation\", \"source_path\", \"processor_version\", \"ordinal\"))"
      (t "knowledge_hypertext_links") gen stamps;
    Printf.sprintf
      "CREATE INDEX IF NOT EXISTS %s ON %s USING btree (\"knowledge_base_id\", \"generation\", \"source_path\")"
      (i "idx_knowledge_hypertext_links_source") (t "knowledge_hypertext_links");
    Printf.sprintf
      "CREATE INDEX IF NOT EXISTS %s ON %s USING btree (\"knowledge_base_id\", \"generation\", \"target_path\")"
      (i "idx_knowledge_hypertext_links_kb_gen_target") (t "knowledge_hypertext_links");
    (* ---- generation registry ---- *)
    Printf.sprintf
      "CREATE TABLE IF NOT EXISTS %s (\"id\" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL, \
       \"knowledge_base_id\" uuid NOT NULL, \"generation\" integer NOT NULL, \"status\" text NOT NULL, \
       \"extractor_version\" text NOT NULL, \"processor_version\" text NOT NULL, \"config_hash\" text NOT NULL, \
       \"service_version\" text NOT NULL, \"source_revision\" text, \"reason\" text DEFAULT '' NOT NULL, \
       \"counts\" jsonb DEFAULT '{}'::jsonb NOT NULL, \"validation\" jsonb, \"error\" text, \
       \"content_root\" text, \"started_at\" timestamptz, \"completed_at\" timestamptz, \
       \"activated_at\" timestamptz, \"retired_at\" timestamptz, %s, \
       CONSTRAINT \"uq_knowledge_index_generations_kb_gen\" UNIQUE (\"knowledge_base_id\", \"generation\"))"
      (t "knowledge_index_generations") stamps;
    Printf.sprintf
      "CREATE UNIQUE INDEX IF NOT EXISTS %s ON %s USING btree (\"knowledge_base_id\") WHERE \"status\" = 'building'"
      (i "uq_knowledge_index_generations_one_building") (t "knowledge_index_generations");
    Printf.sprintf
      "CREATE UNIQUE INDEX IF NOT EXISTS %s ON %s USING btree (\"knowledge_base_id\") WHERE \"status\" = 'validating'"
      (i "uq_knowledge_index_generations_one_validating") (t "knowledge_index_generations");
    Printf.sprintf
      "CREATE UNIQUE INDEX IF NOT EXISTS %s ON %s USING btree (\"knowledge_base_id\") WHERE \"status\" = 'active'"
      (i "uq_knowledge_index_generations_one_active") (t "knowledge_index_generations");
    (* ---- leased job queue ---- *)
    Printf.sprintf
      "CREATE TABLE IF NOT EXISTS %s (\"id\" bigserial PRIMARY KEY, \"knowledge_base_id\" uuid, \
       \"kind\" text NOT NULL, \"status\" text DEFAULT 'queued' NOT NULL, \
       \"priority\" integer DEFAULT 0 NOT NULL, \"dedupe_key\" text NOT NULL, \
       \"payload\" jsonb DEFAULT '{}'::jsonb NOT NULL, \"progress\" jsonb, \"result\" jsonb, \
       \"error\" text, \"attempts\" integer DEFAULT 0 NOT NULL, \"max_attempts\" integer DEFAULT 3 NOT NULL, \
       \"lease_owner\" text, \"lease_expires_at\" timestamptz, \"heartbeat_at\" timestamptz, \
       \"queued_at\" timestamptz DEFAULT now() NOT NULL, \"available_at\" timestamptz DEFAULT now() NOT NULL, \
       \"started_at\" timestamptz, \"completed_at\" timestamptz, %s)"
      (t "knowledge_index_jobs") stamps;
    Printf.sprintf
      "CREATE UNIQUE INDEX IF NOT EXISTS %s ON %s USING btree (\"dedupe_key\") \
       WHERE \"status\" IN ('queued', 'running')"
      (i "uq_knowledge_index_jobs_open_dedupe") (t "knowledge_index_jobs");
    Printf.sprintf
      "CREATE INDEX IF NOT EXISTS %s ON %s USING btree (\"status\", \"available_at\", \"priority\", \"queued_at\")"
      (i "idx_knowledge_index_jobs_claim") (t "knowledge_index_jobs");
    (* ---- transcript ingestion state ---- *)
    Printf.sprintf
      "CREATE TABLE IF NOT EXISTS %s (\"path\" text PRIMARY KEY NOT NULL, \"engine\" text NOT NULL, \
       \"format_version\" text DEFAULT '' NOT NULL, \"mtime_ms\" bigint NOT NULL, \"size_bytes\" bigint NOT NULL, \
       \"thread_id\" text, \"knowledge_base_id\" uuid, \"turn_count\" integer DEFAULT 0 NOT NULL, \
       \"status\" text DEFAULT 'indexed' NOT NULL, \"error\" text, \"indexed_at\" timestamptz DEFAULT now() NOT NULL)"
      (t "knowledge_memory_files");
    Printf.sprintf
      "CREATE INDEX IF NOT EXISTS %s ON %s USING btree (\"thread_id\")"
      (i "idx_knowledge_memory_files_thread") (t "knowledge_memory_files");
    (* ---- content ledger: history, never generation-scoped ---- *)
    Printf.sprintf
      "CREATE TABLE IF NOT EXISTS %s (\"address\" text NOT NULL, \"unit\" text NOT NULL, \
       \"knowledge_base\" text NOT NULL, \"path\" text NOT NULL, \"anchor\" text DEFAULT '' NOT NULL, \
       \"first_revision\" text, \"last_revision\" text, \"git_object\" text, \
       \"first_seen_at\" timestamptz DEFAULT now() NOT NULL, \"last_seen_at\" timestamptz DEFAULT now() NOT NULL, \
       PRIMARY KEY (\"address\", \"knowledge_base\", \"path\", \"anchor\"))"
      (t "knowledge_content_ledger");
    Printf.sprintf
      "CREATE INDEX IF NOT EXISTS %s ON %s USING btree (\"knowledge_base\", \"path\", \"anchor\", \"last_seen_at\")"
      (i "idx_knowledge_content_ledger_location") (t "knowledge_content_ledger");
    (* ---- invariant guards ---- *)
    no_generation_check "knowledge_content_ledger";
    no_generation_check "knowledge_bases";
    no_generation_check "knowledge_index_jobs";
    no_generation_check "knowledge_memory_files";
    (* ---- clean up superseded per-base BM25 indexes of an adopted schema ---- *)
    Printf.sprintf
      "DO $$ DECLARE r record; BEGIN FOR r IN SELECT indexname FROM pg_indexes \
       WHERE schemaname = %s AND (indexname LIKE 'idx\\_knowledge\\_search\\_kb\\_%%\\_bm25' \
       OR indexname LIKE 'ix\\_kn\\_bm25\\_%%') LOOP \
       EXECUTE format('DROP INDEX IF EXISTS %%I.%%I', %s, r.indexname); END LOOP; END $$"
      lit lit;
    created_by_sql schema;
    stamp_sql schema;
  ]

(** Ordered migration steps. v1 is the whole fresh schema. *)
let steps (schema : string) : step list = [ { version = 1; statements = v1_statements schema } ]

(** Steps needed to go from [from_version] to the supported version. *)
let steps_after (schema : string) ~(from_version : int) : step list =
  List.filter (fun s -> s.version > from_version) (steps schema)

let parse_version (s : string) : (int, Err.t) result =
  match int_of_string_opt (String.trim s) with
  | Some n when n >= 0 -> Ok n
  | _ -> Error (Err.make (Err.Schema_version ("schema_meta.schema_version is not an integer (" ^ s ^ ")")) "")


(** Decide what [migrate] must do given the stamped version (or [None] when
    unstamped). A newer version is a refusal, never a silent downgrade. *)
let plan ~(stamped : int option) : ([ `Migrate | `Up_to_date ], Err.t) result =
  match stamped with
  | None -> Ok `Migrate
  | Some v when v > supported_version ->
      Error
        (Err.make
           (Err.Schema_version
           (Printf.sprintf
              "schema version %d is newer than this build supports (%d); upgrade agentkb before using this database"
              v supported_version)) "")
  | Some v when v < supported_version -> Ok `Migrate
  | Some _ -> Ok `Up_to_date
