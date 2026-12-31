(** Pure DSH launch-token contracts. *)

let web_line_pattern = "dsh web: *http://[^ ]*token=\\([A-Za-z0-9_-]+\\)"
let web_line_regex () = Str.regexp web_line_pattern
let find_tokens text = let r = web_line_regex () in let rec loop pos acc = try let p = Str.search_forward r text pos in let tok = Str.matched_group 1 text in loop (p + String.length (Str.matched_string text)) (tok :: acc) with Not_found -> List.rev acc in loop 0 []
let latest_token ~dsh_log ~supervisor_log = match find_tokens supervisor_log @ find_tokens dsh_log with [] -> None | xs -> Some (List.hd (List.rev xs))
let token_path ~cell_dir = Filename.concat cell_dir "dsh-token"
let web_port ~isolated ~dsh_web = if isolated then 3110 else dsh_web
let token_mode = 0o600
let token_file_name = "dsh-token"
let log_names = [ "dsh.log"; "supervisor.log" ]
let web_line_prefix = "dsh web:"
let token_query_key = "token"
let default_web_port = 3110
let dsh_web_port_offset = 3080
let token_strip = true
let token_latest_log_wins = true
let token_fallback_file = true
let token_chmod = true
let token_parent_mkdir = true
