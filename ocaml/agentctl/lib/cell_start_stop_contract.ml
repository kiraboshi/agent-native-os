(** Pure cell start/stop response contracts. *)

let quarantined_error = Json_util.error "quarantined" "cell is QUARANTINED; cannot start"
let start_response ~cell_id = `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("status", `String "active") ]
let stop_response ~cell_id = `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("status", `String "stopped") ]
let proxy_record ~started ~port ~key_id = `Assoc [ ("started", `Bool started); ("port", `Int port); ("key_id", match key_id with Some k -> `String k | None -> `Null) ]
let proxy_audit ~port ~started = `Assoc [ ("port", `Int port); ("started", `Bool started) ]
let start_audit = `Assoc []
let stop_audit = `Assoc []
let start_action = "cell.start"
let stop_action = "cell.stop"
let quota_proxy_action = "cell.quota.proxy"
let start_status = "active"
let stop_status = "stopped"
let start_steps = [ "quota"; "profile"; "comms"; "quota_proxy"; "dsh" ]
let stop_order = [ "dsh"; "comms"; "quota" ]
let start_requires_comms = true
let stop_requires_dsh = true
let start_sets_last_activity = true
let stop_sets_status = true
let start_success_exit = 0
let stop_success_exit = 0
