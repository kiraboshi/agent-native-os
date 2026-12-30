(** Pure cell quota command contracts. *)

let quota_state ~(cell : Yojson.Safe.t) ~cell_dir =
  let quota = match Json_util.member "quota" cell with Some v -> v | None -> `Assoc [] in
  let port = Json_util.int_default "port" quota 0 in
  let tokens = Json_util.int_default "tokens_per_hour" quota 0 in
  `Assoc [ ("cell", `String (Json_util.string_default "id" cell "")); ("port", `Int port); ("tokens_per_hour", `Int tokens); ("ledger", `String (Filename.concat (Filename.concat cell_dir "budget") "quota.json")) ]

let reset_ledger ~cell_id ~reset_at = `Assoc [ ("cell", `String cell_id); ("reset_at", `String reset_at); ("tokens_used", `Int 0) ]
let reset_response ~cell_id = `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("reset", `Bool true) ]
let reset_audit_detail ~had_previous = `Assoc [ ("previous_ledger", `Bool had_previous) ]
let proxy_response ~cell_id ~setup ~proxy = `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("setup", setup); ("proxy", proxy) ]
let proxy_stop_response ~cell_id ~stopped = `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("stopped", `Bool stopped) ]
let proxy_started ~skipped = match skipped with Some s -> `Assoc [ ("started", `Bool false); ("skipped", `String s) ] | None -> `Assoc [ ("started", `Bool true) ]
let quota_subs = [ "show"; "reset"; "proxy" ]
