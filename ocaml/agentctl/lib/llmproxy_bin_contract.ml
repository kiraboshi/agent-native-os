(** Pure llmproxy binary discovery contracts. *)

let stage_binary = "/var/lib/agentctl-service/llmproxy/bin/llmproxy"
let repo_wrapper ~root = Filename.concat (Filename.concat root "bin") "llmproxy"
let result_binary ~root = Filename.concat (Filename.concat (Filename.concat root "result-llmproxy") "bin") "llmproxy"
let build_binary ~root = Filename.concat (Filename.concat (Filename.concat (Filename.concat (Filename.concat (Filename.concat root "ocaml") "llmproxy") "_build") "default") "bin") "main.exe"
let is_executable path = Sys.file_exists path && not (Sys.is_directory path)
let is_wrapper path = Filename.basename path = "llmproxy" && Filename.basename (Filename.dirname path) = "bin"
let resolve_wrapper ~root ~wrapper = if is_wrapper wrapper then match List.find_opt is_executable [ result_binary ~root; build_binary ~root ] with Some p -> Some [ p ] | None -> Some [ wrapper ] else Some [ wrapper ]
let discover ~root ~path_bin = let cands = [ stage_binary; repo_wrapper ~root ] @ (match path_bin with Some p -> [ p ] | None -> []) in match List.find_opt is_executable cands with Some c -> resolve_wrapper ~root ~wrapper:c | None -> Some [ repo_wrapper ~root ]
let default_stage_dir = "/var/lib/agentctl-service/llmproxy/bin"
let default_wrapper_name = "llmproxy"
let default_result_name = "result-llmproxy"
let default_build_path = "ocaml/llmproxy/_build/default/bin/main.exe"
let python_fallback = false
let executable_check = true
let binary_list_singleton = true
let search_order = [ "stage"; "repo-wrapper"; "PATH" ]
let path_lookup_name = "llmproxy"
let wrapper_bin_dir = "bin"
let wrapper_parent_name = "bin"
let llmproxy_name = "llmproxy"
