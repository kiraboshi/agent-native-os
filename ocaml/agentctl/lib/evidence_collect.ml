(** Pure session evidence collection path and artifact contracts. *)

let collect_dir ~evidence_dir ~session ~timestamp = Filename.concat evidence_dir (Printf.sprintf "collect-%s-%s" session timestamp)
let artifact_names = [ "audit.jsonl"; "state.json"; "capability-manifest.json"; "desktop-capability-manifest.json" ]
let latest_report_name = "latest-report.json"
let audit_verify_name = "audit-verify.json"
let copied_names ~present = List.filter (fun name -> List.mem name present) artifact_names @ [ latest_report_name ] @ [ audit_verify_name ]

let copy_source ~runtime ~session_dir ~name =
  match name with
  | "audit.jsonl" -> Filename.concat session_dir "audit.jsonl"
  | "state.json" -> Filename.concat session_dir "state.json"
  | "capability-manifest.json" -> Filename.concat session_dir "capability-manifest.json"
  | "desktop-capability-manifest.json" -> Filename.concat session_dir "desktop-capability-manifest.json"
  | _ -> Filename.concat runtime name

let report_dest ~out = Filename.concat out latest_report_name
let audit_dest ~out = Filename.concat out audit_verify_name

let evidence_response ~ok ~session ~out ~copied ~audit =
  `Assoc [ ("ok", `Bool ok); ("session", `String session); ("out", `String out); ("copied", `List (List.map (fun s -> `String s) copied)); ("audit", audit) ]

let exit_code ~ok = if ok then 0 else 1
