(** Pure msgboard binary, source, and staging path contracts. *)

let home_candidates home = [ Filename.concat (Filename.concat (Filename.concat (Filename.concat (Filename.concat home "Documents") "deepseek-harness") "default-workspace") "fleet") "fireworks-deepseek/msgboard/venv/bin/msgboard"; Filename.concat (Filename.concat home ".local") "bin/msgboard" ]
let is_executable path = Sys.file_exists path && not (Sys.is_directory path)
let is_home_path ~home path = String.length path >= String.length home && String.sub path 0 (String.length home) = home
let source_base home = Filename.concat (Filename.concat (Filename.concat (Filename.concat (Filename.concat home "Documents") "deepseek-harness") "default-workspace") "fleet") "fireworks-deepseek/msgboard"
let source_src home = Filename.concat (Filename.concat (source_base home) "repo") "src"
let source_venv home = Filename.concat (Filename.concat (source_base home) "venv") "lib"
let stage_dir runtime = Filename.concat (Filename.concat runtime "cells") "msgboard"
let staged_marker runtime = Filename.concat (stage_dir runtime) ".staged"
let staged_src runtime = Filename.concat (stage_dir runtime) "src"
let sandbox_python_candidates home = [ Filename.concat (Filename.concat home ".nix-profile/bin") "python3.14"; "/nix/var/nix/profiles/default/bin/python3.14" ]
let sandbox_python_glob_prefix = "*python3-3.14*/bin/python3.14"
let msgboard_bin_env = "AGENTCTL_MSGBOARD_BIN"
let msgboard_source_env = "MSGBOARD_SOURCE"
let home_prefix = "/home/"
let sandbox_python_store_prefix = "/nix/store/"
let stage_marker_name = ".staged"
let staged_dirs = [ "src"; "sp" ]
