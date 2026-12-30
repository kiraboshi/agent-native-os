(** Pure msgboard argv and Prosody path contracts. *)

let bootstrap_code ~stage_src ~stage_sp = Printf.sprintf "import sys; sys.path[:0] = [%S, %S]; from msgboard.cli import main; raise SystemExit(main())" stage_src stage_sp
let isolated_argv ~stage_src ~stage_sp ~python = [ python; "-c"; bootstrap_code ~stage_src ~stage_sp ]
let direct_argv ~binary = [ binary ]
let argv ~isolated ~stage_src ~stage_sp ~python ~binary = if isolated then match stage_src, stage_sp, python with Some s, Some p, Some py -> Some (isolated_argv ~stage_src:s ~stage_sp:p ~python:py) | _ -> None else match binary with Some b -> Some (direct_argv ~binary:b) | None -> None
let is_word_char c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c = '_'
let prosody_path_encode s = let b = Buffer.create (String.length s) in String.iter (fun c -> if is_word_char c then Buffer.add_char b c else Buffer.add_string b (Printf.sprintf "%%%02x" (Char.code c))) s; Buffer.contents b
let shared_vhost_data_dir ~shared_xmpp_dir ~domain = Filename.concat (Filename.concat shared_xmpp_dir "data") (prosody_path_encode domain)
let shared_vhost_cfg_path ~shared_xmpp_dir ~cell_id = Filename.concat (Filename.concat shared_xmpp_dir "vhosts") (cell_id ^ ".cfg.lua")
let shared_vhost_modules = [ "roster"; "sasl"; "mam"; "offline"; "cell_quota" ]
let shared_vhost_disabled_modules = [ "s2s" ]
let default_shared_accounts_max = 50
let default_shared_bytes_max = 100 * 1024 * 1024
let vhost_include_suffix = ".cfg.lua"
let shared_xmpp_dir_name = "xmpp-shared"
let data_dir_name = "data"
let vhosts_dir_name = "vhosts"
