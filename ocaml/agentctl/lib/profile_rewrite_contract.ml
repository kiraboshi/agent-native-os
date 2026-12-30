(** Pure DSH profile quota rewrite contracts. *)

let replace_base_url ~text ~base = Str.global_replace (Str.regexp "baseURL:[ \t]*[^ \t\n]+") ("baseURL: " ^ base) text
let replace_api_key_env ~text = Str.global_replace (Str.regexp "apiKeyEnv:[ \t]*[^ \t\n]+") "apiKeyEnv: CELL_QUOTA_KEY" text
let rewrite ~text ~gateway ~provider ~port = let base = match gateway with Some gw -> gw ^ "/p/" ^ provider | None -> Printf.sprintf "http://127.0.0.1:%d/v1" port in replace_api_key_env ~text:(replace_base_url ~text ~base)
let base_url ~gateway ~provider ~port = match gateway with Some gw -> gw ^ "/p/" ^ provider | None -> Printf.sprintf "http://127.0.0.1:%d/v1" port
let profile_patch_path ~cell_dir ~profile = Filename.concat (Filename.concat (Filename.concat (Filename.concat cell_dir "dsh-home") "profiles") profile) "cordis.patch.yml"
let quota_key_path ~cell_dir = Filename.concat (Filename.concat cell_dir "dsh-home") "quota-key.txt"
let api_key_env = "CELL_QUOTA_KEY"
let base_url_key = "baseURL:"
let api_key_env_key = "apiKeyEnv:"
let patch_name = "cordis.patch.yml"
let key_file_name = "quota-key.txt"
let patch_exists_required = false
let key_mode = 0o600
let profile_root = "dsh-home/profiles"
let base_url_suffix = "/v1"
let gateway_path_prefix = "/p/"
let rewrite_missing_patch_noop = true
let key_write_if_some = true
