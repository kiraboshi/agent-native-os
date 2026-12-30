(** Pure quota, evidence, and mirror-throttle views. *)

let quota_state ~cell_id ~(cell : Yojson.Safe.t) ~ledger_path ~ledger_data ~ledger_error : Yojson.Safe.t =
  let quota = match Json_util.member "quota" cell with Some v -> v | None -> `Assoc [] in
  let base =
    [
      ("cell", `String cell_id);
      ("port", `Int (Json_util.int_default "port" quota 0));
      ("tokens_per_hour", `Int (Json_util.int_default "tokens_per_hour" quota 0));
      ("ledger", `String ledger_path);
    ]
  in
  let fields =
    match ledger_data with
    | Some d -> base @ [ ("ledger_data", d) ]
    | None -> (match ledger_error with Some e -> base @ [ ("ledger_error", `String e) ] | None -> base)
  in
  `Assoc fields

let reset_ledger ~cell_id ~reset_at : Yojson.Safe.t =
  `Assoc [ ("cell", `String cell_id); ("reset_at", `String reset_at); ("tokens_used", `Int 0) ]

let quota_reset_response ~cell_id : Yojson.Safe.t =
  `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("reset", `Bool true) ]

let audit_heads ~(cell : Yojson.Safe.t) ~(comms : Yojson.Safe.t option) : Yojson.Safe.t =
  let main = Cell_audit.cell_verify_chain (match Json_util.string_opt "path" cell with Some p -> p | None -> "") in
  let main_head =
    `Assoc
      [
        ("head", match Json_util.string_opt "last_hash" main with Some s -> `String s | None -> `Null);
        ("ok", `Bool (Json_util.bool_default "ok" main false));
        ("records", `Int (Json_util.int_default "records" main 0));
      ]
  in
  let fields = [ ("audit/cell.jsonl", main_head) ] in
  let fields =
    match comms with
    | None -> fields
    | Some v ->
        fields
        @ [
            ("comms/audit/comms.jsonl",
              `Assoc
                [
                  ("head", match Json_util.string_opt "last_hash" v with Some s -> `String s | None -> `Null);
                  ("ok", `Bool (Json_util.bool_default "ok" v false));
                ]);
          ]
  in
  `Assoc fields

let evidence_report ~report_id ~cell_id ~ts ~(cell : Yojson.Safe.t) ~(audit_heads : Yojson.Safe.t) ~(artifacts : Yojson.Safe.t list) : Yojson.Safe.t =
  `Assoc
    [
      ("report_id", `String report_id);
      ("cell", `String cell_id);
      ("ts", `String ts);
      ("tier", `String (Json_util.string_default "tier" cell "same-uid"));
      ("isolation", match Json_util.member "isolation" cell with Some v -> v | None -> `Null);
      ("mirror_integrity", match Json_util.member "mirror" cell with Some m -> `String (Json_util.string_default "integrity" m "") | None -> `String "");
      ("isolation_caveat", match Json_util.member "isolation_caveat" cell with Some v -> v | None -> `Null);
      ("audit_heads", audit_heads);
      ("artifacts", `List artifacts);
    ]

let artifact ~path ~sha256 ~bytes : Yojson.Safe.t =
  `Assoc [ ("path", `String path); ("sha256", `String sha256); ("bytes", `Int bytes) ]

let evidence_response ~cell_id ~report_id ~report ~artifacts : Yojson.Safe.t =
  `Assoc
    [
      ("ok", `Bool true);
      ("cell", `String cell_id);
      ("report_id", `String report_id);
      ("report", `String report);
      ("artifacts", `Int artifacts);
    ]

let mirror_max_records = 10000
let mirror_max_bytes = 256 * 1024 * 1024

let mirror_lag_state ~records ~bytes : Yojson.Safe.t =
  let throttled = records > mirror_max_records || bytes > mirror_max_bytes in
  `Assoc
    [
      ("records", `Int records);
      ("bytes", `Int bytes);
      ("throttled", `Bool throttled);
      ("max_records", `Int mirror_max_records);
      ("max_bytes", `Int mirror_max_bytes);
    ]
