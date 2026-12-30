(** Pure comms snapshot and cell audit-head contracts. *)

let snapshot ~cell_id ~ts ~domain ~accounts ~data_files =
  `Assoc
    [
      ("cell", `String cell_id);
      ("ts", `String ts);
      ("domain", `String domain);
      ("accounts", match accounts with Some a -> `List (List.map (fun s -> `String s) (List.sort String.compare a)) | None -> `Null);
      ("mam_high_watermark", `Null);
      ("data_files", `List (List.map (fun s -> `String s) (List.filteri (fun i _ -> i < 200) (List.sort String.compare data_files))));
    ]

let snapshot_path ~cell_dir ~timestamp = Filename.concat (Filename.concat (Filename.concat cell_dir "evidence") "comms") (Printf.sprintf "snapshot-%s.json" timestamp)

let snapshot_response ~cell_id ~path ~accounts = `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("snapshot", `String path); ("accounts", match accounts with Some a -> `List (List.map (fun s -> `String s) a) | None -> `Null) ]

let audit_head ~head ~ok ~records = `Assoc [ ("head", match head with Some h -> `String h | None -> `Null); ("ok", `Bool ok); ("records", `Int records) ]
let audit_heads ~main ~comms = `Assoc ([ ("audit/cell.jsonl", main) ] @ (match comms with Some c -> [ ("comms/audit/comms.jsonl", c) ] | None -> []))
let comms_audit_action = "comms.snapshot"
