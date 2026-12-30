(** Pure cell creation layout and spec-default contracts. *)

let cell_state_dirs =
  [
    "runtime/sessions"; "runtime/controller"; "dsh-home/profiles"; "dsh-home/skills";
    "workspace/.dsh/agents/roles"; "workspace/.dsh/agents/instances"; "agent-xmpp";
    "comms/prosody/data"; "comms/msgboard/board-data"; "comms/audit"; "comms/bridge";
    "budget"; "mirror/spool"; "evidence";
  ]
let cell_dir root cell_id = Filename.concat (Filename.concat root "cells") cell_id
let state_dir_path ~cell_dir ~rel = Filename.concat cell_dir rel
let domain cell_id = cell_id ^ ".cells.local"
let service_account cell_id = "agentctl-cell-" ^ cell_id
let xmpp_defaults ~domain ~ports ~spec =
  `Assoc [ ("domain", `String domain); ("c2s_port", `Int (Json_util.int_default "xmpp_c2s" ports 0)); ("muc_domain", `String ("conference." ^ domain)); ("mode", `String (Json_util.string_default "mode" (match Json_util.member "xmpp" spec with Some x -> x | None -> `Assoc []) "per-cell")); ("shared_accounts_max", `Int (Json_util.int_default "shared_accounts_max" (match Json_util.member "xmpp" spec with Some x -> x | None -> `Assoc []) 50)); ("shared_bytes_max", `Int (Json_util.int_default "shared_bytes_max" (match Json_util.member "xmpp" spec with Some x -> x | None -> `Assoc []) (100 * 1024 * 1024))) ]
let lifecycle_defaults () = `Assoc [ ("ttl", `String "8h"); ("lease", `String "30m"); ("on_ttl_expiry", `String "snapshot-destroy"); ("snapshot_retention", `Int 3); ("expires_at", `Null); ("last_activity", `Null) ]
let dsh_defaults ~web_port = `Assoc [ ("profile", `String "cell"); ("web_port", `Int web_port); ("root_agent_role", `String "cell-lead"); ("root_session_id", `Null) ]
let cgroup_path cell_id = "agentctl-cells.slice/cell-" ^ cell_id ^ ".slice"
let default_pids_max = 4096
let default_memory_max = "8G"
let default_cpu_max = "400000 100000"
let default_tokens_per_hour = 2000000
let mirror_integrity ~tier = if tier = "same-uid" then "best-effort" else "enforced"
let isolation_caveat ~tier = if tier = "same-uid" then Some "A3 residual" else None
let spec_invalid errs = Json_util.error "spec_invalid" (String.concat "; " errs)
let alloc_exhausted message = Json_util.error "alloc_exhausted" message
let create_failed message = Json_util.error "create_failed" ("state root creation failed: " ^ message)
let spec_digest spec = Digestif.SHA256.(to_hex (digest_string (Yojson.Safe.to_string spec)))
let spec_digest_fields spec = spec_digest spec
let default_tier = "same-uid"
let default_network_policy = "loopback-only"
let default_xmpp_mode = "per-cell"
let default_shared_accounts_max = 50
let default_shared_bytes_max = 100 * 1024 * 1024
let default_ttl = "8h"
let default_lease = "30m"
let default_on_ttl_expiry = "snapshot-destroy"
let default_snapshot_retention = 3
let default_dsh_profile = "cell"
let default_root_agent_role = "cell-lead"
let default_audit_chain = "audit/cell.jsonl"
