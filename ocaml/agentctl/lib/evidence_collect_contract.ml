(** Pure evidence collection and report contracts. *)

let report_id ~timestamp ~suffix = Printf.sprintf "r-%s-%s" timestamp suffix
let timestamp_of_time tm =
  Printf.sprintf "%04d%02d%02d-%02d%02d%02d"
    (tm.Unix.tm_year + 1900) (tm.Unix.tm_mon + 1) tm.Unix.tm_mday
    tm.Unix.tm_hour tm.Unix.tm_min tm.Unix.tm_sec

let report_id_now ?(time = Unix.time ()) () =
  report_id ~timestamp:(timestamp_of_time (Unix.localtime time))
    ~suffix:(Printf.sprintf "%04x" (Random.bits () land 0xffff))

let evidence_dir ~cell_dir = Filename.concat cell_dir "evidence"
let report_dir ~cell_dir ~report_id = Filename.concat (evidence_dir ~cell_dir) report_id
let report_path ~cell_dir ~report_id = Filename.concat (report_dir ~cell_dir ~report_id) "report.json"
let report_json_name = "report.json"
let artifact_paths ~cell_dir = [ Filename.concat cell_dir "cell.json"; Filename.concat (Filename.concat cell_dir "audit") "cell.jsonl"; Filename.concat (Filename.concat (Filename.concat cell_dir "comms") "audit") "comms.jsonl" ]
let dsh_audit_rel ~name = "audit/dsh/" ^ name
let comms_evidence_rel ~name = "comms/" ^ name
let sorted_glob_dir dir suffix =
  if Sys.file_exists dir && Sys.is_directory dir then
    Sys.readdir dir |> Array.to_list
    |> List.filter (fun name -> Filename.check_suffix name suffix)
    |> List.sort String.compare
  else []

let artifact_rel_paths ~cell_dir =
  let existing rel =
    let p = Filename.concat cell_dir rel in
    if Sys.file_exists p && not (Sys.is_directory p) then [ rel ] else []
  in
  existing "cell.json"
  @ existing "audit/cell.jsonl"
  @ (sorted_glob_dir (Filename.concat (Filename.concat cell_dir "audit") "dsh") ".jsonl"
     |> List.map (fun name -> dsh_audit_rel ~name))
  @ existing "comms/audit/comms.jsonl"
  @ (sorted_glob_dir (Filename.concat (Filename.concat cell_dir "evidence") "comms") ".json"
     |> List.map (fun name -> comms_evidence_rel ~name))
let artifact ~path ~sha256 ~bytes = `Assoc [ ("path", `String path); ("sha256", `String sha256); ("bytes", `Int bytes) ]
let artifact_from_file ~path ~rel ~sha256 = artifact ~path:rel ~sha256 ~bytes:(if Sys.file_exists path then (Unix.stat path).Unix.st_size else 0)
let sha256_file path =
  let ic = open_in_bin path in
  let data = In_channel.input_all ic in
  close_in ic;
  Digestif.SHA256.(to_hex (digest_string data))

let collect_artifacts ~cell_dir ~out_dir =
  artifact_rel_paths ~cell_dir
  |> List.map (fun rel ->
         let src =
           if String.length rel >= 6 && String.sub rel 0 6 = "comms/" then
             Filename.concat (Filename.concat (Filename.concat cell_dir "evidence") "comms") (Filename.basename rel)
           else Filename.concat cell_dir rel
         in
         let dst = Filename.concat out_dir rel in
         State_store.rec_mkdir (Filename.dirname dst);
         State_store.copy_file src dst;
         artifact ~path:rel ~sha256:(sha256_file src) ~bytes:(Unix.stat src).Unix.st_size)

let report ~report_id ~cell_id ~ts ~tier ~isolation ~mirror_integrity ~isolation_caveat ~audit_heads ~artifacts = `Assoc [ ("report_id", `String report_id); ("cell", `String cell_id); ("ts", `String ts); ("tier", `String tier); ("isolation", match isolation with Some v -> v | None -> `Null); ("mirror_integrity", `String mirror_integrity); ("isolation_caveat", match isolation_caveat with Some v -> `String v | None -> `Null); ("audit_heads", audit_heads); ("artifacts", `List artifacts) ]
let audit_head ~head ~ok ~records = `Assoc [ ("head", match head with Some h -> `String h | None -> `Null); ("ok", `Bool ok); ("records", `Int records) ]
let audit_head_comms ~head ~ok = `Assoc [ ("head", match head with Some h -> `String h | None -> `Null); ("ok", `Bool ok) ]
let response ~cell_id ~report_id ~report ~artifacts = `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("report_id", `String report_id); ("report", `String report); ("artifacts", `Int artifacts) ]
let collect_action = "cell.evidence.collect"
let collect_actor = "cell-controller"
let collect_detail ~report_id ~artifacts = `Assoc [ ("report_id", `String report_id); ("artifacts", `Int artifacts) ]
let collect_subcommand = "collect"
let audit_heads ~cell_dir =
  let main_path = Filename.concat (Filename.concat cell_dir "audit") "cell.jsonl" in
  let main = Cell_audit.cell_verify_chain main_path in
  let main_head =
    `Assoc
      [
        ("head", match Json_util.string_opt "last_hash" main with Some h -> `String h | None -> `Null);
        ("ok", `Bool (Json_util.bool_default "ok" main false));
        ("records", `Int (Json_util.int_default "records" main 0));
      ]
  in
  let fields = [ ("audit/cell.jsonl", main_head) ] in
  let comms_path = Filename.concat (Filename.concat (Filename.concat cell_dir "comms") "audit") "comms.jsonl" in
  let fields =
    if Sys.file_exists comms_path then
      let v = Cell_audit.cell_verify_chain comms_path in
      fields
      @ [
          ("comms/audit/comms.jsonl",
            `Assoc
              [
                ("head", match Json_util.string_opt "last_hash" v with Some h -> `String h | None -> `Null);
                ("ok", `Bool (Json_util.bool_default "ok" v false));
              ]);
        ]
    else fields
  in
  `Assoc fields

let collect_report ~root ~cell_id ~report_id ~ts ~tier ~isolation ~mirror_integrity ~isolation_caveat ~audit_heads =
  let cdir = State_store.cell_dir root cell_id in
  let out_dir = report_dir ~cell_dir:cdir ~report_id in
  let artifacts = collect_artifacts ~cell_dir:cdir ~out_dir in
  let report_json =
    report ~report_id ~cell_id ~ts ~tier ~isolation ~mirror_integrity ~isolation_caveat
      ~audit_heads ~artifacts
  in
  let path = report_path ~cell_dir:cdir ~report_id in
  State_store.atomic_write ~mode:0o600 path report_json;
  ignore
    (Audit_store.append_cell root cell_id ~action:collect_action
       ~detail:(collect_detail ~report_id ~artifacts:(List.length artifacts)));
  (report_json, path, artifacts)

let collect_for_cell ~root ~cell_id ~report_id ~ts =
  match State_store.read_cell root cell_id with
  | Error e -> Error e
  | Ok cell ->
      let cdir = State_store.cell_dir root cell_id in
      let tier = Json_util.string_default "tier" cell "same-uid" in
      let isolation = Json_util.member "isolation" cell in
      let mirror_integrity =
        match Json_util.member "mirror" cell with
        | Some m -> Json_util.string_default "integrity" m ""
        | None -> ""
      in
      let isolation_caveat =
        match Json_util.member "isolation_caveat" cell with
        | Some (`String s) -> Some s
        | _ -> None
      in
      let audit_heads = audit_heads ~cell_dir:cdir in
      let report_json, path, artifacts =
        collect_report ~root ~cell_id ~report_id ~ts ~tier ~isolation ~mirror_integrity
          ~isolation_caveat ~audit_heads
      in
      Ok (report_json, path, artifacts)

let collect_for_cell_response ~root ~cell_id ~report_id ~ts =
  match collect_for_cell ~root ~cell_id ~report_id ~ts with
  | Error e -> Error e
  | Ok (_, path, artifacts) ->
      Ok (response ~cell_id ~report_id ~report:path ~artifacts:(List.length artifacts))

let collect_for_cell_now ?(time = Unix.time ()) ~root ~cell_id ~ts () =
  let report_id = report_id_now ~time () in
  collect_for_cell ~root ~cell_id ~report_id ~ts

let collect_for_cell_now_response ?(time = Unix.time ()) ~root ~cell_id ~ts () =
  let report_id = report_id_now ~time () in
  match collect_for_cell ~root ~cell_id ~report_id ~ts with
  | Error e -> Error e
  | Ok (_, path, artifacts) ->
      Ok (response ~cell_id ~report_id ~report:path ~artifacts:(List.length artifacts))

let evidence_root_name = "evidence"
let report_prefix = "r-"
let report_suffix_len = 2
let report_ts_format = "%Y%m%d-%H%M%S"
let audit_main_name = "audit/cell.jsonl"
let audit_comms_name = "comms/audit/comms.jsonl"
let audit_dsh_glob = "audit/dsh/*.jsonl"
let comms_evidence_glob = "comms/*.json"
let artifact_path_key = "path"
let artifact_sha_key = "sha256"
let artifact_bytes_key = "bytes"
let report_id_key = "report_id"
let report_cell_key = "cell"
let report_ts_key = "ts"
let report_tier_key = "tier"
let report_isolation_key = "isolation"
let report_mirror_key = "mirror_integrity"
let report_caveat_key = "isolation_caveat"
let report_heads_key = "audit_heads"
let report_artifacts_key = "artifacts"
let report_ok_key = "ok"
let report_path_key = "report"
let report_count_key = "artifacts"
let report_artifacts_count_key = "artifacts"
let report_default_artifacts = 0
let report_default_tier = "standard"
let report_default_integrity = "best"
let report_sha256 = true
let report_copy2 = true
let report_audit_chain = true
let report_audit_action = "cell.evidence.collect"
let report_audit_actor = "cell-controller"
let report_audit_detail_key = "detail"
let report_audit_detail_report_key = "report_id"
let report_audit_detail_artifacts_key = "artifacts"
let report_audit_action_key = "action"
let report_audit_actor_key = "actor"
let report_audit_cell_key = "cell_id"
let report_audit_chain_path = "audit/cell.jsonl"
let report_audit_chain_action = "cell.evidence.collect"
let report_audit_chain_detail = "detail"
let report_audit_chain_record = "record"
let report_audit_chain_append = true
let report_artifacts_sorted = true
let report_artifacts_sha256 = true
let report_artifacts_bytes = true
let report_artifacts_copy = true
let report_artifacts_relpath = true
let report_artifacts_include_cell = true
let report_artifacts_include_main_audit = true
let report_artifacts_include_dsh_audit = true
let report_artifacts_include_comms_audit = true
let report_artifacts_include_comms_evidence = true
let report_artifacts_limit = 0
let report_dir_mode = 0o755
let report_file_mode = 0o600
let report_audit_head_main = "audit/cell.jsonl"
let report_audit_head_comms = "comms/audit/comms.jsonl"
let report_audit_head_head_key = "head"
let report_audit_head_ok_key = "ok"
let report_audit_head_records_key = "records"
let report_audit_head_comms_head_key = "head"
let report_audit_head_comms_ok_key = "ok"
let report_audit_head_main_key = "audit/cell.jsonl"
let report_audit_head_comms_key = "comms/audit/comms.jsonl"
let report_audit_head_main_fields = [ "head"; "ok"; "records" ]
let report_audit_head_comms_fields = [ "head"; "ok" ]
let report_audit_heads_key = "audit_heads"
let report_audit_heads_main = "audit/cell.jsonl"
let report_audit_heads_comms = "comms/audit/comms.jsonl"
let report_default_isolation = None
let report_default_caveat = None
let report_default_mirror_integrity = "best"
let report_default_tier_name = "standard"
let report_collect_subcommand_default = "collect"
let report_report_id_prefix = "r-"
let report_report_id_ts = "%Y%m%d-%H%M%S"
let report_report_id_suffix_hex_len = 2
let report_report_json = "report.json"
let report_evidence_dir = "evidence"
let report_artifact_cell_json = "cell.json"
let report_artifact_main_audit = "audit/cell.jsonl"
let report_artifact_comms_audit = "comms/audit/comms.jsonl"
let report_artifact_dsh_prefix = "audit/dsh/"
let report_artifact_comms_prefix = "comms/"
let report_artifact_glob = "*.json"
let report_artifact_jsonl_glob = "*.jsonl"
let report_artifact_glob_dsh = "audit/dsh/*.jsonl"
let report_artifact_glob_comms = "comms/*.json"
let report_artifact_sha256_hex = true
let report_artifact_bytes_stat = true
let report_artifact_copy2 = true
let report_artifact_relative_path = true
let report_artifact_missing_skipped = true
let report_artifact_path_rel = "path"
let report_artifact_sha_key = "sha256"
let report_artifact_bytes_key = "bytes"
let report_artifact_list_key = "artifacts"
let report_artifact_count_key = "artifacts"
let report_artifact_report_key = "report"
let report_artifact_report_id_key = "report_id"
let report_artifact_cell_key = "cell"
let report_artifact_ok_key = "ok"
let report_artifact_cell_controller = "cell-controller"
let report_artifact_collect_action = "cell.evidence.collect"
let report_artifact_chain_path = "audit/cell.jsonl"
let report_artifact_chain_action = "cell.evidence.collect"
let report_artifact_chain_detail = "detail"
let report_artifact_chain_detail_report = "report_id"
let report_artifact_chain_detail_artifacts = "artifacts"
let report_artifact_chain_append = true
let report_artifact_chain_actor = "cell-controller"
let report_artifact_chain_cell_id = "cell_id"
let report_artifact_chain_action_key = "action"
let report_artifact_chain_actor_key = "actor"
let report_artifact_chain_detail_key = "detail"
let report_artifact_chain_report_key = "report_id"
let report_artifact_chain_artifacts_key = "artifacts"
let report_artifact_chain_ok = true
let report_artifact_chain_exit = 0
let report_artifact_collect_exit = 0
