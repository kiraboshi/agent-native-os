(** Pure cell GC and init-spec contracts. *)

let reason_ttl_expired = "ttl_expired"
let reason_bootstrap_failed = "bootstrap_failed"
let reason ~expires_at ~now ~status = match expires_at with Some exp when String.compare now exp >= 0 -> Some reason_ttl_expired | _ -> if status = "bootstrap_failed" then Some reason_bootstrap_failed else None
let reap_record ~cell_id ~reason = `Assoc [ ("cell", `String cell_id); ("reason", `String reason) ]
let gc_response ~apply ~reaps = `Assoc [ ("dry_run", `Bool (not apply)); ("reap", `List reaps) ]
let init_spec_exists_error ~path = Json_util.error "exists" (path ^ " exists (use --force)")
let init_spec_response ~path = `Assoc [ ("ok", `Bool true); ("spec", `String path) ]
let default_spec_name = "cell.toml"
let dry_run_default = true
let gc_exit_ok = 0
let gc_reap_status = "bootstrap_failed"
let gc_reason_order = [ "ttl_expired"; "bootstrap_failed" ]
let force_flag = "--force"
let apply_flag = "--apply"
let gc_sort = "cell-id"
