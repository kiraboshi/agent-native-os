(** Pure cell doctor check contracts. *)

let check ~name ~ok ~detail ~required = `Assoc [ ("name", `String name); ("ok", `Bool ok); ("detail", `String detail); ("required", `Bool required) ]
let required_ok checks = List.for_all (fun c -> not (Json_util.bool_default "required" c true) || Json_util.bool_default "ok" c false) checks
let response ~checks = `Assoc [ ("ok", `Bool (required_ok checks)); ("checks", `List checks) ]
let exit_code ~ok = if ok then 0 else 1
let required_names = [ "prosody"; "prosodyctl"; "msgboard"; "bwrap"; "seccomp"; "shared-vhost-quota-module"; "llmproxy" ]
let optional_names = [ "nft" ]
let default_detail ~name ~found = if found then name else "not found"
let gateway_checks_required = false
let ok_result ~checks = required_ok checks
let checks_list_response ~checks = response ~checks
