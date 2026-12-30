(** Pure DSH launch-log and token parsing contracts. *)

let token_re = Str.regexp "dsh web:[ \t]+http://[^ \t\n]+[?&]token=\\([A-Za-z0-9_-]+\\)"
let parse_tokens text =
  let pos = ref 0 in
  let out = ref [] in
  (try while true do
     ignore (Str.search_forward token_re text !pos);
     out := Str.matched_group 1 text :: !out;
     pos := Str.match_end ()
   done with Not_found -> ());
  List.rev !out
let latest_token texts = List.fold_left (fun acc text -> match List.rev (parse_tokens text) with last :: _ -> Some last | [] -> acc) None texts
let token_sources = [ "dsh.log"; "supervisor.log" ]
let token_file_name = "dsh-token"
let run_dir ~cell_dir = Filename.concat cell_dir "run"
let token_source_path ~cell_dir ~name = Filename.concat (run_dir ~cell_dir) name
let token_path ~cell_dir = Filename.concat cell_dir token_file_name
let parse_token_or_cached ~texts ~cached = match latest_token texts with Some t -> Some t | None -> cached
let token_log_priority = token_sources
let dsh_web_line_prefix = "dsh web:"
