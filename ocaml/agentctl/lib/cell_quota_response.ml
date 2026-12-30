(** Pure cell quota command response contracts. *)

let ledger_path ~cell_dir = Filename.concat (Filename.concat cell_dir "quota") "ledger.json"
let base_state ~cell_id ~port ~tokens_per_hour ~ledger = `Assoc [ ("cell", `String cell_id); ("port", `Int port); ("tokens_per_hour", `Int tokens_per_hour); ("ledger", `String ledger) ]
let add_optional field value state = match value with Some v -> `Assoc ((field, v) :: (match state with `Assoc f -> List.remove_assoc field f | _ -> [])) | None -> state
let ledger_data state data = add_optional "ledger_data" (Some data) state
let ledger_error state error = add_optional "ledger_error" (Some (`String error)) state
let proxy_health state health = add_optional "proxy_health" (Some health) state
let proxy_health_error state error = add_optional "proxy_health_error" (Some (`String error)) state
let proxy_stop_response ~cell_id ~stopped = `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("stopped", `Bool stopped) ]
let proxy_start_response ~cell_id ~setup ~proxy = `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("setup", setup); ("proxy", proxy) ]
let reset_response ~cell_id = `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("reset", `Bool true) ]
let reset_ledger ~cell_id ~reset_at = `Assoc [ ("cell", `String cell_id); ("reset_at", `String reset_at); ("tokens_used", `Int 0) ]
let reset_record ~cell_id ~reset_at ~previous = `Assoc [ ("cell", `String cell_id); ("reset_at", `String reset_at); ("previous", match previous with Some p -> p | None -> `Null) ]
let proxy_audit_detail ~port ~started = `Assoc [ ("port", `Int port); ("started", `Bool started) ]
let reset_audit_detail ~previous_ledger = `Assoc [ ("previous_ledger", `Bool previous_ledger) ]
let quota_subcommands = [ "show"; "proxy"; "reset" ]
let default_sub = "show"
let quota_error = "agentctl cell quota: show|reset"
let health_timeout = 3.0
let show_exit_ok = 0
