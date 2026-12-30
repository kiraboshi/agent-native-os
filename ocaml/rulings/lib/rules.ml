(** The rule language: parse a [~~~rulings] block into rules with predicates,
    and evaluate predicates with three-valued logic (pass | fail | unknown).

    Port of rulings' src/lib/conform.mjs (parseRules / tokenize / parseExpr /
    evalNode). *)

open Util

let rules_version = 1
let surfaces = [ "api"; "worker"; "runtime"; "frontend"; "infra"; "docs"; "schema"; "config" ]

type tristate = Pass | Fail | Unknown

let truth (b : bool) : tristate = if b then Pass else Fail
let and3 a b = match (a, b) with Fail, _ | _, Fail -> Fail | Unknown, _ | _, Unknown -> Unknown | Pass, Pass -> Pass
let or3 a b = match (a, b) with Pass, _ | _, Pass -> Pass | Unknown, _ | _, Unknown -> Unknown | Fail, Fail -> Fail
let not3 = function Pass -> Fail | Fail -> Pass | Unknown -> Unknown
let to_string = function Pass -> "pass" | Fail -> "fail" | Unknown -> "unknown"

type arg =
  | AStr of string
  | AWord of string
  | APair of string * string
  | ASet of string list

type expr =
  | EOr of expr * expr
  | EAnd of expr * expr
  | EUntil of expr * expr
  | ENot of expr
  | ETerm of string
  | ECall of string * arg list * expr option

type evidence = Check of string | Review of string

type rule = {
  name : string;
  when_ : string option;
  forbid : string option;
  require : string option;
  invariant : string option;
  evidence : evidence option;
  message : string option;
  predicate : (string * expr) option;
}

type parsed = { rules : rule list; errors : string list }

(* ---------- tokenizer ---------- *)

type tok = TStr of string | TId of string | TOp of string

let tokenize (s : string) : tok list =
  let n = String.length s in
  let out = ref [] in
  let i = ref 0 in
  while !i < n do
    let c = s.[!i] in
    if c = ' ' || c = '\t' || c = '\n' || c = '\r' then incr i
    else if c = '-' && !i + 1 < n && s.[!i + 1] = '>' then (out := TOp "->" :: !out; i := !i + 2)
    else if c = '(' || c = ')' || c = ',' || c = '|' || c = '{' || c = '}' then (out := TOp (String.make 1 c) :: !out; incr i)
    else if c = '*' then (out := TOp "*" :: !out; incr i)
    else if c = '"' then (
      let j = ref (!i + 1) in
      let b = Buffer.create 16 in
      while !j < n && s.[!j] <> '"' do Buffer.add_char b s.[!j]; incr j done;
      if !j >= n then failwith "unterminated string";
      out := TStr (Buffer.contents b) :: !out;
      i := !j + 1)
    else if c = '/' then (
      let j = ref (!i + 1) in
      let b = Buffer.create 16 in
      while !j < n && s.[!j] <> '/' do Buffer.add_char b s.[!j]; incr j done;
      if !j >= n then failwith "unterminated pattern";
      out := TStr (Buffer.contents b) :: !out;
      i := !j + 1)
    else if (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c = '_' then (
      let j = ref !i in
      while
        !j < n
        && let d = s.[!j] in
           (d >= 'A' && d <= 'Z') || (d >= 'a' && d <= 'z') || (d >= '0' && d <= '9') || d = '_' || d = '.' || d = '-'
      do incr j done;
      out := TId (String.sub s !i (!j - !i)) :: !out;
      i := !j)
    else failwith (Printf.sprintf "unexpected character \"%c\"" c)
  done;
  List.rev !out

let builtin fn =
  List.mem fn
    [ "changed"; "path"; "imports"; "symbol_defined"; "symbol_in"; "owning_file"; "route_registered";
      "field_present"; "test_exists"; "has_owner"; "in_scope"; "changed_symbol"; "policy_change";
      "check"; "review" ]

(* ---------- parser ---------- *)

let parse_expr (s : string) : expr =
  let toks = Array.of_list (tokenize s) in
  let n = Array.length toks in
  let pos = ref 0 in
  let peek () = if !pos < n then Some toks.(!pos) else None in
  let take () = let t = peek () in incr pos; t in
  let is_op v = match peek () with Some (TOp x) when x = v -> true | _ -> false in
  let is_word v = match peek () with Some (TId x) when x = v -> true | _ -> false in
  let expect v = match take () with Some (TOp x) when x = v -> () | _ -> failwith (Printf.sprintf "expected \"%s\"" v) in
  let rec or_expr () =
    let left = ref (and_expr ()) in
    while is_word "or" do
      ignore (take ());
      left := EOr (!left, and_expr ())
    done;
    !left
  and and_expr () =
    let left = ref (not_expr ()) in
    let continue_ = ref true in
    while !continue_ && (is_word "and" || is_word "unless") do
      let w = match take () with Some (TId x) -> x | _ -> assert false in
      let right = not_expr () in
      left := if w = "and" then EAnd (!left, right) else EUntil (!left, right)
    done;
    !left
  and not_expr () = if is_word "not" then (ignore (take ()); ENot (not_expr ())) else atom ()
  and atom () =
    match peek () with
    | None -> failwith "unexpected end of predicate"
    | Some (TOp "(") ->
        ignore (take ());
        let e = or_expr () in
        expect ")";
        e
    | Some (TOp v) -> failwith (Printf.sprintf "unexpected \"%s\"" v)
    | Some (TStr v) -> ignore (take ()); ECall (v, [], None)
    | Some (TId fn) -> (
        ignore (take ());
        if not (builtin fn) then failwith (Printf.sprintf "unknown predicate \"%s\"" fn);
        if not (is_op "(") then failwith (Printf.sprintf "predicate \"%s\" needs parentheses" fn);
        ignore (take ());
        let args = ref [] in
        while not (is_op ")") do
          (match peek () with
          | None -> failwith (Printf.sprintf "missing \")\" after %s" fn)
          | Some (TId v) when v = "any" || v = "descendant" -> ignore (take ()); args := AWord v :: !args
          | Some (TId a) when !pos + 1 < n && (match toks.(!pos + 1) with TOp "->" -> true | _ -> false) ->
              ignore (take ());
              ignore (take ());
              (match take () with Some (TId b) -> args := APair (a, b) :: !args | _ -> failwith "expected a word after ->")
          | Some (TOp "{") ->
              ignore (take ());
              let set = ref [] in
              while not (is_op "}") do
                match take () with
                | None -> failwith "unterminated set"
                | Some (TOp ",") -> ()
                | Some (TStr v) | Some (TId v) | Some (TOp v) -> set := v :: !set
              done;
              ignore (take ());
              args := ASet (List.rev !set) :: !args
          | Some (TStr v) -> ignore (take ()); args := AStr v :: !args
          | Some (TId v) -> ignore (take ()); args := AWord v :: !args
          | Some (TOp v) -> ignore (take ()); args := AWord v :: !args);
          if is_op "," then ignore (take ())
        done;
        ignore (take ());
        let scope = ref None in
        if is_word "in" then (
          ignore (take ());
          match peek () with
          | None -> failwith "expected target after \"in\""
          | Some (TId t) when builtin t && !pos + 1 < n && (match toks.(!pos + 1) with TOp "(" -> true | _ -> false) -> scope := Some (atom ())
          | Some (TId t) ->
              ignore (take ());
              scope := Some (ETerm t)
          | Some _ -> failwith "expected target after \"in\"");
        ECall (fn, List.rev !args, !scope))
  in
  let e = or_expr () in
  if !pos < n then (
    match toks.(!pos) with
    | TOp v | TId v | TStr v -> failwith (Printf.sprintf "unexpected \"%s\" after predicate" v));
  e

let parse_predicate (src : string) : (string * expr, string) result =
  let s = norm_ws src in
  if s = "" then Error "empty predicate"
  else match parse_expr s with e -> Ok (s, e) | exception Failure m -> Error m

let parse_evidence (text : string) : (evidence option, string) result =
  let s = norm_ws text in
  if s = "" then Ok None
  else
    let re = Str.regexp "^\\(check\\|review\\)(\"\\([^\"]*\\)\")$" in
    if Str.string_match re s 0 && Str.match_end () = String.length s then
      Ok (Some (if Str.matched_group 1 s = "check" then Check (Str.matched_group 2 s) else Review (Str.matched_group 2 s)))
    else Error "evidence must be check(\"…\") or review(\"…\")"

(* ---------- rule block parsing ---------- *)

type raw_rule = {
  rname : string;
  mutable when_ : string option;
  mutable forbid : string option;
  mutable require : string option;
  mutable invariant : string option;
  mutable evidence_text : string option;
  mutable message_text : string option;
}

let raw_of_json (j : Yojson.Safe.t) : raw_rule =
  let s k = Json.string_opt k j in
  { rname = (match s "name" with Some n -> n | None -> ""); when_ = s "when"; forbid = s "forbid"; require = s "require";
    invariant = s "invariant"; evidence_text = s "evidence"; message_text = s "message" }

let append_field (r : raw_rule) (k : string) (v : string) : unit =
  let set cur = match cur with Some p -> Some (p ^ "\n" ^ v) | None -> Some v in
  match k with
  | "when" -> r.when_ <- set r.when_
  | "forbid" -> r.forbid <- set r.forbid
  | "require" -> r.require <- set r.require
  | "invariant" -> r.invariant <- set r.invariant
  | "evidence" -> r.evidence_text <- set r.evidence_text
  | "message" -> r.message_text <- set r.message_text
  | _ -> ()

let finish_rules (raws : raw_rule list) (errors : string list ref) : rule list =
  List.map
    (fun r ->
      let preds =
        List.filter_map (fun (k, v) -> match v with Some _ -> Some k | None -> None)
          [ ("forbid", r.forbid); ("require", r.require); ("invariant", r.invariant) ]
      in
      let preds = List.map (fun k -> if k = "forbid" then "forbid" else k) preds in
      if List.length preds <> 1 then errors := Printf.sprintf "rule %s: needs exactly one of forbid, require, invariant" r.rname :: !errors;
      let pred_src = match preds with p :: _ -> (match p with "forbid" -> r.forbid | "require" -> r.require | _ -> r.invariant) | [] -> None in
      let predicate =
        match pred_src with
        | None -> None
        | Some s -> ( match parse_predicate s with Ok p -> Some p | Error m -> errors := Printf.sprintf "rule %s: %s" r.rname m :: !errors; None)
      in
      let evidence =
        match r.evidence_text with
        | None -> None
        | Some s -> ( match parse_evidence s with Ok e -> e | Error m -> errors := Printf.sprintf "rule %s: %s" r.rname m :: !errors; None)
      in
      let message = match r.message_text with Some m -> Some (norm_ws m) | None -> None in
      { name = r.rname; when_ = r.when_; forbid = r.forbid; require = r.require; invariant = r.invariant; evidence; message; predicate })
    raws

let parse_rules_text ?(version = rules_version) (text : string) : parsed =
  let errors = ref [] in
  if version <> rules_version then (
    errors := Printf.sprintf "unsupported rules version %d (this evaluator understands %d)" version rules_version :: !errors;
    { rules = []; errors = List.rev !errors })
  else (
    let raws = ref [] in
    let cur = ref None in
    let key = ref None in
    List.iter
      (fun raw ->
        if trim raw = "" || starts_with ~prefix:"#" (trim raw) then ()
        else
          let head =
            try
              ignore (Str.search_forward (Str.regexp "^rule[ \t]+\\([A-Za-z0-9_-]+\\)[ \t]*:[ \t]*$") raw 0);
              Some (Str.matched_group 1 raw)
            with Not_found -> None
          in
          match head with
          | Some name ->
              let r = { rname = name; when_ = None; forbid = None; require = None; invariant = None; evidence_text = None; message_text = None } in
              raws := r :: !raws;
              cur := Some r;
              key := None
          | None -> (
              match !cur with
              | None -> errors := Printf.sprintf "rule block: \"%s\" is outside a rule" (trim raw) :: !errors
              | Some r ->
                  let kv =
                    try
                      ignore (Str.search_forward (Str.regexp "^[ \t]+\\([a-z]+\\):[ \t]*\\(.*\\)$") raw 0);
                      Some (Str.matched_group 1 raw, Str.matched_group 2 raw)
                    with Not_found -> None
                  in
                  (match kv with
                  | Some (k, v) when List.mem k [ "when"; "forbid"; "require"; "invariant"; "evidence"; "message" ] ->
                      key := Some k;
                      append_field r k v
                  | _ when !key <> None && String.length raw > 0 && (raw.[0] = ' ' || raw.[0] = '\t') ->
                      (match !key with Some k -> append_field r k (trim raw) | None -> ())
                  | _ -> errors := Printf.sprintf "rule %s: cannot parse \"%s\"" r.rname (trim raw) :: !errors)))
      (split_lines text);
    let rules = finish_rules (List.rev !raws) errors in
    { rules; errors = List.rev !errors })

(** Rules recorded in a record-v2 ruling's JSON (the scoped subset of the
    rulings record JSON: a "rules" string, or a list of rule objects). *)
let parse_rules_of_ruling (rules : string option) : parsed =
  match rules with None -> { rules = []; errors = [] } | Some text -> parse_rules_text text

(* ---------- three-valued evaluation ---------- *)

type change_file = {
  path : string;
  diff : string;
  content : string;
  added : string list;
}

type change = {
  root : string;
  base : string;
  head : string;
  head_rev : string;
  files : change_file list;
  mutable scope : string;
}

type glossary_term = { symbols : string list; paths : string list }
type owner = { pattern : string; owners : string list }
type review = { subject : string; revision : string }

type context = {
  glossary : (string * glossary_term) list;
  owners : owner list option;
  reviews : review list;
  run_checks : bool;
  timeout_s : float;
  tree : Scope.tree;
  change : change;
  descendants : bool;
}

let glob_to_re (g : string) : string =
  let b = Buffer.create (String.length g + 8) in
  Buffer.add_char b '^';
  let n = String.length g in
  let i = ref 0 in
  while !i < n do
    let c = g.[!i] in
    if c = '*' && !i + 1 < n && g.[!i + 1] = '*' then (Buffer.add_string b ".*"; i := !i + 2)
    else if c = '*' then (Buffer.add_string b "[^/]*"; incr i)
    else if String.contains ".+^${}()|[]\\" c then (Buffer.add_char b '\\'; Buffer.add_char b c; incr i)
    else (Buffer.add_char b c; incr i)
  done;
  Buffer.add_char b '$';
  Buffer.contents b

let glob_match g s = try ignore (Str.search_forward (Str.regexp (glob_to_re g)) s 0); Str.match_end () = String.length s with Not_found -> false

let escape_re (s : string) : string =
  let b = Buffer.create (String.length s + 4) in
  String.iter (fun c -> if String.contains ".*+?^${}()|[]\\" c then Buffer.add_char b '\\'; Buffer.add_char b c) s;
  Buffer.contents b

let contains_re (hay : string) (pat : string) : bool =
  try ignore (Str.search_forward (Str.regexp pat) hay 0); true with Not_found -> false

let surfaces_of (change : change) (cfg_surfaces : (string * string list) list) : string list =
  let default_patterns =
    [ ("api", [ "^src/apps/api-server/" ]); ("worker", [ "^src/apps/worker/" ]);
      ("runtime", [ "^src/apps/\\(agent-runtime\\|event-handler\\|blossom-runtime\\)/"; "^agent-runtime/" ]);
      ("frontend", [ "^src/apps/frontend/" ]); ("infra", [ "^\\(infra\\|deploy\\|nix\\)/" ]); ("docs", [ "^docs/"; "\\.md$" ]);
      ("schema", [ "schema|migration" ]); ("config", [ "^config/" ]) ]
  in
  let patterns = List.filter (fun (k, _) -> not (List.mem_assoc k cfg_surfaces)) default_patterns @ cfg_surfaces in
  let hit = ref [] in
  let add s = if not (List.mem s !hit) then hit := s :: !hit in
  List.iter
    (fun f ->
      List.iter
        (fun (s, pats) ->
          List.iter
            (fun pat ->
              let re = try pat with _ -> pat in
              if contains_re f.path ("\\(" ^ re ^ "\\)") || (try ignore (Str.search_forward (Str.regexp pat) f.path 0); true with Not_found -> false) then add s)
            pats)
        patterns;
      let ext = List.rev (String.split_on_char '.' f.path) |> List.hd in
      if List.mem ext [ "ts"; "tsx"; "js"; "mjs" ] && !hit = [] then add "code")
    change.files;
  (* any path segment equal to a surface name (or its plural) counts *)
  List.iter
    (fun f ->
      List.iter
        (fun seg ->
          let seg = String.lowercase_ascii seg in
          if List.mem seg surfaces then add seg
          else if ends_with ~suffix:"s" seg && List.mem (String.sub seg 0 (String.length seg - 1)) surfaces then
            add (String.sub seg 0 (String.length seg - 1)))
        (String.split_on_char '/' f.path))
    change.files;
  List.rev !hit

let read_owners (root : string) : owner list option =
  let candidates = [ "CODEOWNERS"; ".github/CODEOWNERS"; "docs/CODEOWNERS" ] in
  match List.find_opt (fun n -> file_exists (Filename.concat root n)) candidates with
  | None -> None
  | Some n ->
      let lines = split_lines (read_file (Filename.concat root n)) in
      Some
        (List.filter_map
           (fun l ->
             let l = trim l in
             if l = "" || starts_with ~prefix:"#" l then None
             else match String.split_on_char ' ' l |> List.filter (fun x -> x <> "") with
               | pat :: rest -> Some { pattern = pat; owners = rest }
               | [] -> None)
           lines)

let load_config (root : string) : Yojson.Safe.t =
  let p = Filename.concat root "rulings.config.json" in
  if not (file_exists p) then `Assoc [] else match Json.of_string (read_file p) with Ok j -> j | Error _ -> `Assoc []

let glossary_of_config (cfg : Yojson.Safe.t) : (string * glossary_term) list =
  match Json.member_opt "glossary" cfg with
  | Some (`Assoc fields) ->
      List.map
        (fun (k, v) ->
          let syms = match Json.list_opt "symbols" v with Some l -> List.filter_map (function `String x -> Some x | _ -> None) l | None -> [] in
          let paths = match Json.list_opt "paths" v with Some l -> List.filter_map (function `String x -> Some x | _ -> None) l | None -> [] in
          (k, { symbols = syms; paths }))
        fields
  | _ -> []

let reviews_of_config (cfg : Yojson.Safe.t) : review list =
  match Json.list_opt "reviews" cfg with
  | Some l ->
      List.filter_map
        (function
          | `Assoc _ as o -> (
              match (Json.string_opt "subject" o, Json.string_opt "revision" o) with
              | Some s, Some r -> Some { subject = s; revision = r }
              | _ -> None)
          | _ -> None)
        l
  | None -> []

let surface_patterns_of_config (cfg : Yojson.Safe.t) : (string * string list) list =
  match Json.member_opt "surfaces" cfg with
  | Some (`Assoc fields) ->
      List.map
        (fun (k, v) ->
          (k, match v with `List l -> List.filter_map (function `String x -> Some x | _ -> None) l | _ -> []))
        fields
  | _ -> []

let arg_string = function AStr s | AWord s -> Some s | _ -> None
let arg_set = function ASet s -> s | AStr s -> [ s ] | AWord s -> [ s ] | APair (a, _) -> [ a ]

let arg_pair = function APair (a, b) -> Some (a, b) | _ -> None

let eval_node (ctx : context) (node : expr) : tristate =
  let change = ctx.change in
  let files = change.files in
  let has fn = match List.assoc_opt fn ctx.glossary with Some t -> t | None -> { symbols = []; paths = [] } in
  let changed_surfaces = surfaces_of change (surface_patterns_of_config (load_config ctx.change.root)) in
  let changed s = List.mem s changed_surfaces in
  let file_path glob = List.exists (fun f -> glob_match glob f.path) files in
  let imports sym =
    List.exists
      (fun f ->
        let lines = split_lines f.diff in
        List.exists
          (fun l ->
            (contains l "import" && contains_re l ("\\(^\\|[^A-Za-z0-9_]\\)" ^ escape_re sym ^ "\\([^A-Za-z0-9_]\\|$\\)"))
            || contains_re l (escape_re sym ^ "\\s*("))
          lines)
      files
  in
  let symbol_defined name =
    let re = "(?:function|const|let|class|interface|type)\\s+" ^ escape_re name ^ "\\b" in
    List.exists (fun f -> List.exists (fun l -> contains_re l re) f.added) files
  in
  let symbol_in name term = List.mem name (has term).symbols in
  let owning_file term p = List.exists (fun g -> glob_match g p) (has term).paths in
  let route_registered pat =
    let re = Str.regexp (escape_re pat |> Str.global_replace (Str.regexp "\\\\\\*\\\\\\*") ".*" |> Str.global_replace (Str.regexp "\\\\\\*") "[^/]*") in
    List.exists
      (fun f ->
        List.exists (fun l -> (try ignore (Str.search_forward re l 0); true with Not_found -> false) && contains_re (f.path ^ l) "registry\\|operation\\|route") f.added)
      files
  in
  let field_present f =
    let schema, field = match String.index_opt f '.' with Some i -> (String.sub f 0 i, String.sub f (i + 1) (String.length f - i - 1)) | None -> (f, f) in
    List.exists
      (fun x ->
        contains_re x.path (escape_re schema)
        && List.exists (fun l -> contains l field) x.added)
      files
  in
  let test_exists pat =
    let re = Str.regexp (glob_to_re pat) in
    List.exists
      (fun p ->
        let rel = if starts_with ~prefix:(change.root ^ "/") p then String.sub p (String.length change.root + 1) (String.length p - String.length change.root - 1) else p in
        try ignore (Str.search_forward re rel 0); Str.match_end () = String.length rel with Not_found -> false)
      (walk_files ~pred:(fun _ -> true) change.root)
  in
  let has_owner pat =
    match ctx.owners with
    | None -> false
    | Some os ->
        List.exists (fun o -> o.pattern = "*" || glob_match o.pattern pat || contains pat o.pattern) os
  in
  let changed_symbol set =
    List.exists
      (fun f ->
        List.exists
          (fun l -> List.exists (fun s -> contains_re l (escape_re s ^ "\\s*(")) set)
          f.added)
      files
  in
  let policy_change from to_ =
    List.exists
      (fun f ->
        ends_with ~suffix:".md" f.path && contains f.path "/rulings/"
        && (try ignore (Str.search_forward (Str.regexp ("^-?policy: *" ^ escape_re from ^ " *$")) f.diff 0); true with Not_found -> false)
        && (try ignore (Str.search_forward (Str.regexp ("^+policy: *" ^ escape_re to_ ^ " *$")) f.diff 0); true with Not_found -> false))
      files
  in
  let review subject =
    if List.exists (fun r -> r.subject = subject && (r.revision = change.head_rev || r.revision = change.head)) ctx.reviews then Pass else Unknown
  in
  let rec go = function
    | EOr (a, b) -> or3 (go a) (go b)
    | EAnd (a, b) -> and3 (go a) (go b)
    | EUntil (a, b) -> ( match go a with Fail -> Pass | x -> and3 x (not3 (go b)))
    | ENot a -> not3 (go a)
    | ETerm _ -> Unknown
    | ECall (fn, args, scope) -> (
        let first = match args with a :: _ -> Some a | [] -> None in
        let second = match args with _ :: b :: _ -> Some b | _ -> None in
        match fn with
        | "in_scope" ->
            (match first with
            | Some (AWord ("descendant" | "any")) -> Pass
            | Some a ->
                let name = match arg_string a with Some s -> s | None -> "" in
                truth (name = change.scope || (ctx.descendants && Scope.is_under ctx.tree change.scope name))
            | None -> Unknown)
        | "changed_symbol" -> (
            let set = match first with Some a -> arg_set a | None -> [] in
            let v = truth (changed_symbol set) in
            match scope with
            | Some (ETerm name) ->
                if List.assoc_opt name ctx.glossary = None then Unknown
                else and3 v (truth (List.exists (fun f -> owning_file name f.path) files))
            | _ -> v)
        | "owning_file" -> (
            match first with
            | Some a when arg_string a <> None ->
                let term = Option.get (arg_string a) in
                if List.assoc_opt term ctx.glossary = None then Unknown
                else truth (List.exists (fun f -> owning_file term f.path) files)
            | _ -> Unknown)
        | "symbol_in" -> (
            match (first, second) with
            | Some a, Some b when arg_string a <> None && arg_string b <> None ->
                let name = Option.get (arg_string a) and term = Option.get (arg_string b) in
                if List.assoc_opt term ctx.glossary = None then Unknown else truth (symbol_in name term)
            | _ -> Unknown)
        | "check" -> (
            match first with
            | Some a when arg_string a <> None -> if ctx.run_checks then truth (run_check ~root:change.root ~timeout_s:ctx.timeout_s (Option.get (arg_string a)) = "pass") else Unknown
            | _ -> Unknown)
        | "review" -> ( match first with Some a when arg_string a <> None -> review (Option.get (arg_string a)) | _ -> Unknown)
        | _ -> (
            let s1 = match first with Some a -> Option.value (arg_string a) ~default:"" | None -> "" in
            let s2 = match second with Some a -> Option.value (arg_string a) ~default:"" | None -> "" in
            try
              truth
                (match fn with
                | "changed" -> changed s1
                | "path" -> file_path s1
                | "imports" -> imports s1
                | "symbol_defined" -> symbol_defined s1
                | "route_registered" -> route_registered s1
                | "field_present" -> field_present s1
                | "test_exists" -> test_exists s1
                | "has_owner" -> has_owner s1
                | "changed_symbol" -> changed_symbol (arg_set (match first with Some a -> a | None -> ASet []))
                | "policy_change" -> policy_change s1 s2
                | _ -> false)
            with _ -> Unknown))
  in
  go node

let rule_applies (ctx : context) (r : rule) : tristate =
  match r.when_ with
  | None -> Pass
  | Some w -> (
      match parse_predicate w with
      | Error _ -> Unknown
      | Ok (_, ast) -> eval_node ctx ast)

(** Evaluate one rule's predicate (with the forbid inversion and evidence).
    Returns the outcome tristate for the rule itself: Pass = conforms,
    Fail = violates, Unknown = needs decision. *)
let eval_rule (ctx : context) (r : rule) : tristate * string option =
  match r.predicate with
  | None -> (Unknown, None)
  | Some (_, ast) ->
      let v = eval_node ctx ast in
      let v = match r.forbid with Some _ -> (match v with Pass -> Fail | Fail -> Pass | Unknown -> Unknown) | None -> v in
      let ev =
        match r.evidence with
        | None -> None
        | Some (Check cmd) -> Some (if ctx.run_checks then truth (run_check ~root:ctx.change.root ~timeout_s:ctx.timeout_s cmd = "pass") else Unknown)
        | Some (Review subject) ->
            Some (if List.exists (fun x -> x.subject = subject && (x.revision = ctx.change.head_rev || x.revision = ctx.change.head)) ctx.reviews then Pass else Unknown)
      in
      let v = match (v, ev) with Pass, Some e when e <> Pass -> (match e with Fail -> Fail | _ -> Unknown) | _ -> v in
      let ev_text =
        match r.evidence with
        | None -> None
        | Some (Check cmd) -> Some (Printf.sprintf "check(%s): %s" (Yojson.Safe.to_string (`String cmd)) (to_string (Option.value ev ~default:Unknown)))
        | Some (Review subject) -> Some (Printf.sprintf "review(%s): %s" (Yojson.Safe.to_string (`String subject)) (to_string (Option.value ev ~default:Unknown)))
      in
      (v, ev_text)
