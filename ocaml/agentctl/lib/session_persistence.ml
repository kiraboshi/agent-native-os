(** Pure session persistence and protected-file contracts. *)

let protected_session_files = [ "state.json"; "audit.jsonl"; "audit.jsonl.lock"; "capability-manifest.json"; "desktop-capability-manifest.json" ]
let state_tmp_path state_path = Filename.chop_suffix state_path ".json" ^ ".tmp"
let state_mode = 0o600
let directory_mode = 0o700
let is_protected name = List.mem name protected_session_files
let chown_root_excluded ~path ~session_dir = path = session_dir
let should_chown_path ~service_account ~exists = service_account && exists
let should_chown_file ~name = not (is_protected name)
let should_skip_symlink = true
let save_parent_created = true
let save_atomic = true
let state_json = fun data -> data
