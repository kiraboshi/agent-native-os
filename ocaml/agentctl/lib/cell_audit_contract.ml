(** Pure cell audit verification and quarantine contracts. *)

let chain_paths ~cell_dir =
  [ Filename.concat (Filename.concat cell_dir "audit") "cell.jsonl" ] @
  (let d = Filename.concat (Filename.concat cell_dir "audit") "dsh" in if Sys.file_exists d && Sys.is_directory d then Sys.readdir d |> Array.to_list |> List.filter (fun n -> Filename.check_suffix n ".jsonl") |> List.sort String.compare |> List.map (fun n -> Filename.concat d n) else []) @
  (let p = Filename.concat (Filename.concat (Filename.concat cell_dir "comms") "audit") "comms.jsonl" in if Sys.file_exists p then [ p ] else [])
let main_chain_path ~cell_dir = Filename.concat (Filename.concat cell_dir "audit") "cell.jsonl"
let comms_chain_path ~cell_dir = Filename.concat (Filename.concat (Filename.concat cell_dir "comms") "audit") "comms.jsonl"
let response ~cell_id ~ok ~chains ~head_hash = `Assoc [ ("cell", `String cell_id); ("ok", `Bool ok); ("chains", chains); ("head_hash", match head_hash with Some h -> `String h | None -> `Null) ]
let all_ok ~chains = List.for_all (fun (_, c) -> Json_util.bool_default "ok" c false) chains
let broken_chains ~chains = List.filter_map (fun (k, c) -> if Json_util.bool_default "ok" c true then None else Some (k, match Json_util.member "reason" c with Some v -> v | None -> `Null)) chains
let quarantine_update ~(cell : Yojson.Safe.t) = let audit = match Json_util.member "audit" cell with Some (`Assoc f) -> f | _ -> [] in `Assoc (("status", `String "QUARANTINED") :: ("audit", `Assoc (("verified", `Bool false) :: audit)) :: List.remove_assoc "status" (List.remove_assoc "audit" (match cell with `Assoc f -> f | _ -> [])))
let broken_action = "audit.broken"
let quarantine_status = "QUARANTINED"
let audit_ok_exit = 0
let audit_fail_exit = 1
let audit_verified_field = "verified"
let audit_head_field = "head_hash"
let verify_subcommand = "verify"
let default_subcommand = "verify"
let audit_error = "agentctl cell audit: verify"
let chain_names = [ "audit/cell.jsonl"; "comms/audit/comms.jsonl"; "audit/dsh/*.jsonl" ]
let quarantine_flag = "quarantined"
let broken_detail = "chains"

let rec jsonl_files root =
  if not (Sys.file_exists root) then []
  else if Sys.is_directory root then
    Sys.readdir root |> Array.to_list |> List.sort String.compare
    |> List.concat_map (fun name -> jsonl_files (Filename.concat root name))
  else if Filename.check_suffix root ".jsonl" then [ root ]
  else []

let archive_audit_chains ~(cell_dir : string) ~(archive_dir : string) ~(cell_id : string) =
  State_store.rec_mkdir archive_dir;
  let audit_dir = Filename.concat cell_dir "audit" in
  let files = jsonl_files audit_dir in
  List.iter
    (fun src ->
      let dst = Filename.concat archive_dir (Printf.sprintf "cell-%s-%s" cell_id (Filename.basename src)) in
      State_store.copy_file src dst)
    files;
  List.map Filename.basename files
