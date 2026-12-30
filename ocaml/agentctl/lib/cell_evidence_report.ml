(** Pure cell evidence report contracts. *)

let report_id ~timestamp ~random_suffix = Printf.sprintf "r-%s-%s" timestamp random_suffix
let evidence_dir ~cell_dir ~report_id = Filename.concat (Filename.concat cell_dir "evidence") report_id
let report_path ~cell_dir ~report_id = Filename.concat (evidence_dir ~cell_dir ~report_id) "report.json"
let artifact_entries ~cell_dir =
  let existing rel = let p = Filename.concat cell_dir rel in if Sys.file_exists p && not (Sys.is_directory p) then [ rel ] else [] in
  existing "cell.json" @ existing "audit/cell.jsonl" @ existing "comms/audit/comms.jsonl"
let artifact_record ~path ~sha256 ~bytes = `Assoc [ ("path", `String path); ("sha256", `String sha256); ("bytes", `Int bytes) ]
let report ~report_id ~cell_id ~timestamp ~tier ~isolation ~mirror_integrity ~isolation_caveat ~audit_heads ~artifacts =
  `Assoc [ ("report_id", `String report_id); ("cell", `String cell_id); ("ts", `String timestamp); ("tier", `String tier); ("isolation", match isolation with Some v -> v | None -> `Null); ("mirror_integrity", `String mirror_integrity); ("isolation_caveat", match isolation_caveat with Some v -> v | None -> `Null); ("audit_heads", audit_heads); ("artifacts", `List artifacts) ]
let response ~cell_id ~report_id ~report ~artifact_count = `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("report_id", `String report_id); ("report", `String report); ("artifacts", `Int artifact_count) ]
let audit_detail ~report_id ~artifact_count = `Assoc [ ("report_id", `String report_id); ("artifacts", `Int artifact_count) ]
let evidence_action = "cell.evidence.collect"
let exit_ok = 0
