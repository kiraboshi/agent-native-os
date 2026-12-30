(** Credential redaction; see the .mli. *)

type result = { text : string; counts : (string * int) list }

(* Str is byte-based; POSIX classes [[:alnum:]] etc. work on bytes for ASCII
   which is all the patterns need. \b is approximated with a boundary helper. *)

let kinds =
  [
    "private-key";
    "anthropic-key";
    "openai-key";
    "openrouter-key";
    "github-token";
    "slack-token";
    "aws-key";
    "google-key";
    "jwt";
    "bearer";
    "url-credential";
    "labelled-secret";
  ]

let is_word c =
  (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
  || c = '_'

let word_boundary s i =
  (* true if position i is a \b boundary: between word and non-word *)
  let n = String.length s in
  let before = i > 0 && is_word s.[i - 1] in
  let after = i < n && is_word s.[i] in
  before <> after

let search_forward_opt re s pos =
  try Some (Str.search_forward re s pos) with Not_found -> None

let apply_private_key s =
  (* from BEGIN ... to the matching END ... or end of input *)
  let begin_re = Str.regexp "-----BEGIN [A-Z ]*PRIVATE KEY\\( BLOCK\\)?-----" in
  let end_re = Str.regexp "-----END [A-Z ]*PRIVATE KEY\\( BLOCK\\)?-----" in
  let n = String.length s in
  let buf = Buffer.create n in
  let pos = ref 0 in
  let count = ref 0 in
  let rec loop () =
    if !pos >= n then ()
    else
      match search_forward_opt begin_re s !pos with
      | Some _ ->
          let bstart = Str.match_beginning () in
          let bend = Str.match_end () in
          Buffer.add_substring buf s !pos (bstart - !pos);
          (* find END after bend *)
          let stop =
            match search_forward_opt end_re s bend with
            | Some _ -> Str.match_end ()
            | None -> n
          in
          let matched = String.sub s bstart (stop - bstart) in
          Buffer.add_string buf "[redacted:private-key]";
          let lost = ref 0 in
          String.iter (fun c -> if c = '\n' then incr lost) matched;
          for _ = 1 to !lost do
            Buffer.add_char buf '\n'
          done;
          incr count;
          pos := stop;
          loop ()
      | None ->
          Buffer.add_substring buf s !pos (n - !pos);
          pos := n
  in
  loop ();
  (Buffer.contents buf, !count)

let re_anthropic = Str.regexp "sk-ant-[A-Za-z0-9_-][A-Za-z0-9_-]*"
let re_openai = Str.regexp "sk-\\(proj-\\|svcacct-\\)?[A-Za-z0-9_-][A-Za-z0-9_-]*"
let re_openrouter = Str.regexp "sk-or-v1-[A-Za-z0-9][A-Za-z0-9]*"
let re_github = Str.regexp "\\(gh[pousr]_[A-Za-z0-9][A-Za-z0-9]*\\|github_pat_[A-Za-z0-9_][A-Za-z0-9_]*\\)"
let re_slack = Str.regexp "xox[abpors]-[A-Za-z0-9-][A-Za-z0-9-]*"
let re_aws = Str.regexp "\\(AKIA\\|ASIA\\)[A-Z0-9][A-Z0-9]*"
let re_google = Str.regexp "AIza[A-Za-z0-9_-][A-Za-z0-9_-]*"
let re_jwt = Str.regexp "eyJ[A-Za-z0-9_-][A-Za-z0-9_-]*\\.eyJ[A-Za-z0-9_-][A-Za-z0-9_-]*\\.[A-Za-z0-9_-][A-Za-z0-9_-]*"

let re_bearer = Str.regexp_case_fold "\\(bearer\\|basic\\)[ \t]+[A-Za-z0-9._~+/=-][A-Za-z0-9._~+/=-]*"
let re_urlcred = Str.regexp_case_fold "\\([a-z][a-z0-9+.-]*://\\)[^ \t\n\r:/@]+:[^ \t\n\r@/]+@"
let re_labelled =
  Str.regexp_case_fold
    "\\(\\([A-Za-z0-9]+[_-]\\)*\\(api[_-]?key\\|secret[_-]?access[_-]?key\\|access[_-]?token\\|auth[_-]?token\\|secret\\|password\\|passwd\\|token\\|x-ux-token\\|private[_-]?key\\)[\"']?[ \t]*[:=][ \t]*[\"']?\\)[^ \t\n\r\"',;][^ \t\n\r\"',;]*"

(* Enforce a minimum length on the secret tail after a prefix. For
   [replace_word] variants we use a helper that scans the regexp match and
   accepts it only when the secret portion is long enough. *)
let replace_word_min re ~prefix_group ~suffix ~min_secret ~token_prefix s =
  let n = String.length s in
  let buf = Buffer.create n in
  let count = ref 0 in
  let pos = ref 0 in
  let rec loop () =
    match search_forward_opt re s !pos with
    | None -> Buffer.add_substring buf s !pos (n - !pos)
    | Some _ ->
      let mstart = Str.match_beginning () in
      let mend = Str.match_end () in
      let g k = try Str.matched_group k s with Not_found -> "" in
      if mend = mstart then (
        if mstart < n then (
          Buffer.add_substring buf s !pos (mstart - !pos + 1);
          pos := mstart + 1;
          loop ()))
      else
        let prefix = if prefix_group = 0 then "" else g prefix_group in
        let secret_len = mend - mstart - String.length prefix in
        let boundary_ok =
          if prefix_group = 0 then word_boundary s mstart
          else true
        in
        if (not boundary_ok) || secret_len < min_secret then (
          Buffer.add_substring buf s !pos (mstart - !pos + 1);
          pos := mstart + 1;
          loop ())
        else (
          Buffer.add_substring buf s !pos (mstart - !pos);
          let matched = String.sub s mstart (mend - mstart) in
          Buffer.add_string buf prefix;
          Buffer.add_string buf (token_prefix ^ suffix);
          let lost = ref 0 in
          String.iter (fun c -> if c = '\n' then incr lost) matched;
          let prefix_nl = ref 0 in
          String.iter (fun c -> if c = '\n' then incr prefix_nl) prefix;
          for _ = 1 to max 0 (!lost - !prefix_nl) do
            Buffer.add_char buf '\n'
          done;
          incr count;
          pos := mend;
          loop ())
  in
  loop ();
  (Buffer.contents buf, !count)

let redact (text : string) : result =
  let counts = Hashtbl.create 12 in
  let record kind c =
    if c > 0 then Hashtbl.replace counts kind (c + (match Hashtbl.find_opt counts kind with Some n -> n | None -> 0))
  in
  let s = text in
  let s, c = apply_private_key s in
  record "private-key" c;
  let s, c = replace_word_min re_anthropic ~prefix_group:0 ~suffix:"" ~min_secret:16 ~token_prefix:"[redacted:anthropic-key]" s in
  record "anthropic-key" c;
  let s, c = replace_word_min re_openai ~prefix_group:0 ~suffix:"" ~min_secret:20 ~token_prefix:"[redacted:openai-key]" s in
  record "openai-key" c;
  let s, c = replace_word_min re_openrouter ~prefix_group:0 ~suffix:"" ~min_secret:20 ~token_prefix:"[redacted:openrouter-key]" s in
  record "openrouter-key" c;
  let s, c = replace_word_min re_github ~prefix_group:0 ~suffix:"" ~min_secret:20 ~token_prefix:"[redacted:github-token]" s in
  record "github-token" c;
  let s, c = replace_word_min re_slack ~prefix_group:0 ~suffix:"" ~min_secret:10 ~token_prefix:"[redacted:slack-token]" s in
  record "slack-token" c;
  let s, c = replace_word_min re_aws ~prefix_group:0 ~suffix:"" ~min_secret:16 ~token_prefix:"[redacted:aws-key]" s in
  record "aws-key" c;
  let s, c = replace_word_min re_google ~prefix_group:0 ~suffix:"" ~min_secret:30 ~token_prefix:"[redacted:google-key]" s in
  record "google-key" c;
  let s, c = replace_word_min re_jwt ~prefix_group:0 ~suffix:"" ~min_secret:8 ~token_prefix:"[redacted:jwt]" s in
  record "jwt" c;
  let s, c = replace_word_min re_bearer ~prefix_group:1 ~suffix:" [redacted:bearer]" ~min_secret:16 ~token_prefix:"" s in
  record "bearer" c;
  let s, c = replace_word_min re_urlcred ~prefix_group:1 ~suffix:"@[redacted:url-credential]" ~min_secret:1 ~token_prefix:"" s in
  record "url-credential" c;
  let s, c = replace_word_min re_labelled ~prefix_group:1 ~suffix:"[redacted:labelled-secret]" ~min_secret:8 ~token_prefix:"" s in
  record "labelled-secret" c;
  let counts_list =
    List.filter_map (fun k -> match Hashtbl.find_opt counts k with Some n when n > 0 -> Some (k, n) | _ -> None) kinds
  in
  { text = s; counts = counts_list }

let redact_text text = (redact text).text
