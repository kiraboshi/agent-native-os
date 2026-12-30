(** Pure comms snapshot response contracts. *)

let evidence_dir ~cell_dir = Filename.concat (Filename.concat cell_dir "evidence") "comms"
let snapshot_path ~cell_dir ~timestamp = Filename.concat (evidence_dir ~cell_dir) ("snapshot-" ^ timestamp ^ ".json")
let accounts_file ~cell_dir = Filename.concat (Filename.concat cell_dir "agent-xmpp") "accounts.json"
let prosody_data_dir ~cell_dir = Filename.concat (Filename.concat (Filename.concat cell_dir "comms") "prosody") "data"
let snapshot ~cell_id ~timestamp ~domain ~accounts ~data_files = `Assoc [ ("cell", `String cell_id); ("ts", `String timestamp); ("domain", `String domain); ("accounts", match accounts with Some xs -> `List (List.map (fun s -> `String s) xs) | None -> `Null); ("mam_high_watermark", `Null); ("data_files", `List (List.map (fun s -> `String s) data_files)) ]
let response ~cell_id ~snapshot ~accounts = `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("snapshot", `String snapshot); ("accounts", match accounts with Some xs -> `List (List.map (fun s -> `String s) xs) | None -> `Null) ]
let audit_detail ~path = `Assoc [ ("path", `String path) ]
let snapshot_action = "comms.snapshot"
let data_file_limit = 200
let accounts_sort = true
let snapshot_prefix = "snapshot-"
let snapshot_suffix = ".json"
let snapshot_file_name ~timestamp = snapshot_prefix ^ timestamp ^ snapshot_suffix
