(** Pure demo-report and session-evidence contracts. *)

type demo_report = {
  session : string;
  started_at : string;
  finished_at : string option;
  steps : Yojson.Safe.t list;
  ok : bool;
  error : string option;
  evidence_dir : string option;
  missing_evidence : string list;
}

let step ~name ~ts fields =
  `Assoc ([ ("step", `String name); ("ts", `String ts) ] @ fields)

let make_report ~session ~started_at =
  { session; started_at; finished_at = None; steps = []; ok = false; error = None; evidence_dir = None; missing_evidence = [] }

let add_step r s = { r with steps = r.steps @ [ s ] }
let finish r ~finished_at ~evidence_dir ~missing_evidence =
  { r with finished_at = Some finished_at; evidence_dir = Some evidence_dir; missing_evidence; ok = r.ok && missing_evidence = [] }

let to_json r : Yojson.Safe.t =
  `Assoc
    [
      ("session", `String r.session);
      ("started_at", `String r.started_at);
      ("finished_at", match r.finished_at with Some s -> `String s | None -> `Null);
      ("steps", `List r.steps);
      ("ok", `Bool r.ok);
      ("error", match r.error with Some e -> `String e | None -> `Null);
      ("evidence_dir", match r.evidence_dir with Some e -> `String e | None -> `Null);
      ("missing_evidence", `List (List.map (fun s -> `String s) r.missing_evidence));
    ]

let required_evidence = [ "screen-recording.mp4"; "desktop-before.png"; "desktop-after.png"; "window-after.png" ]

let missing_evidence ~dir =
  List.filter (fun name -> let p = Filename.concat dir name in not (Sys.file_exists p) || (Unix.stat p).Unix.st_size = 0) required_evidence

let evidence_collect_view ~session ~out ~copied ~audit =
  `Assoc [ ("ok", `Bool (Json_util.bool_default "ok" audit false)); ("session", `String session); ("out", `String out); ("copied", `List (List.map (fun s -> `String s) copied)); ("audit", audit) ]

let demo_url ~http_port = Printf.sprintf "http://127.0.0.1:%d/index.html" http_port
let demo_session_label ~session = "demo-" ^ session
