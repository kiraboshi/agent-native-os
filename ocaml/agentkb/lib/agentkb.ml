(** agentkb — the agent-native-os knowledge service library. *)

module Version = Version
module Ids = Ids
module Err = Err
module Json = Json
module Config = Config
module Store_sig = Store_sig
module Ref_parse = Ref_parse
module Content_address = Content_address
module Markdown = Markdown
module Okf = Okf
module Hypertext = Hypertext
module Redact = Redact
module Query = Query
module Extractor = Extractor
module Discovery = Discovery
module Git_source = Git_source
module Harness_sig = Harness_sig
module Memory_source = Memory_source
module Store_fake = Store_fake
module Store_pg = Store_pg
module Token = Token
module Jobs = Jobs
module Http = Http
module Service = Service
module Indexer = Indexer
module Reducer = Reducer
module Turn_summary = Turn_summary
module Harness_dsh = Harness_dsh
module Harness_codex = Harness_codex
module Harness_pi = Harness_pi
module Harness_omp = Harness_omp
module Mcp = Mcp
module Pool = Pool
module Migrate = Migrate
module Validate_db = Validate_db

(* The reducer's redaction seam is wired once here: every turn the memory
   source writes is redacted with the pure-core [Redact] patterns (K34). *)
let () =
  Reducer.set_redactor (fun s ->
      let r = Redact.redact s in
      (r.Redact.text, r.Redact.counts))
