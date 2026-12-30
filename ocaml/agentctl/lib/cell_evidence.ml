(** Pure cell evidence report contracts. *)

let report_id ~timestamp ~suffix = Printf.sprintf "r-%s-%s" timestamp suffix
let out_dir ~cell_dir ~id = Filename.concat (Filename.concat cell_dir "evidence") id
let report_path ~cell_dir ~id = Filename.concat (out_dir ~cell_dir ~id) "report.json"

let artifact ~path ~sha256 ~bytes = `Assoc [ ("path", `String path); ("sha256", `String sha256); ("bytes", `Int bytes) ]

let report ~report_id ~cell_id ~ts ~tier ~isolation ~mirror_integrity ~isolation_caveat ~audit_heads ~artifacts =
  `Assoc
    [
      ("report_id", `String report_id);
      ("cell", `String cell_id);
      ("ts", `String ts);
      ("tier", `String tier);
      ("isolation", match isolation with Some v -> v | None -> `Null);
      ("mirror_integrity", `String mirror_integrity);
      ("isolation_caveat", match isolation_caveat with Some v -> `String v | None -> `Null);
      ("audit_heads", audit_heads);
      ("artifacts", `List artifacts);
    ]

let collect_response ~cell_id ~report_id ~report ~artifacts =
  `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("report_id", `String report_id); ("report", `String report); ("artifacts", `Int artifacts) ]

let audit_detail ~report_id ~artifacts = `Assoc [ ("report_id", `String report_id); ("artifacts", `Int artifacts) ]
let artifact_names = [ "cell.json"; "audit/cell.jsonl"; "comms/audit/comms.jsonl" ]
