(** OKF concepts; see the .mli. *)

type edge_type =
  | Markdown_link
  | Citation
  | Derived_from
  | Promoted_from
  | Supersedes
  | Depends_on
  | Relaxes
  | Library_link

let string_of_edge_type = function
  | Markdown_link -> "markdown_link"
  | Citation -> "citation"
  | Derived_from -> "derived_from"
  | Promoted_from -> "promoted_from"
  | Supersedes -> "supersedes"
  | Depends_on -> "depends_on"
  | Relaxes -> "relaxes"
  | Library_link -> "library_link"

type edge = {
  edge_type : edge_type;
  target_concept_id : string option;
  target_path : string option;
  target_resource : string option;
  label : string option;
  metadata : Yojson.Safe.t;
}

type concept = {
  concept_id : string;
  path : string;
  type_ : string;
  title : string;
  description : string option;
  resource : string option;
  tags : string list;
  frontmatter : Yojson.Safe.t;
  body : string;
  edges : edge list;
}

type issue = { code : string; message : string }

type parse_result = {
  is_concept_path : bool;
  concept : concept option;
  issues : issue list;
}

(* ------------------------------------------------------------------ *)
(* Paths *)

let normalize_page_path p =
  let p = String.map (fun c -> if c = '\\' then '/' else c) p in
  let n = String.length p in
  let s = ref 0 in
  while !s < n && p.[!s] = '/' do
    incr s
  done;
  let t = ref n in
  while !t > !s && p.[!t - 1] = '/' do
    decr t
  done;
  let p = String.sub p !s (!t - !s) in
  (* collapse "." segments and a/b/.. *)
  let parts = String.split_on_char '/' p in
  let stack = ref [] in
  List.iter
    (fun seg ->
      match seg with
      | "" | "." -> ()
      | ".." -> (match !stack with _ :: rest -> stack := rest | [] -> ())
      | s -> stack := s :: !stack)
    parts;
  match List.rev !stack with
  | [] -> "index.md"
  | segs -> String.concat "/" segs

let basename p =
  match String.rindex_opt p '/' with
  | None -> p
  | Some i -> String.sub p (i + 1) (String.length p - i - 1)

let is_concept_path page_path =
  let n = normalize_page_path page_path in
  let lc = String.lowercase_ascii n in
  let ends_md =
    String.length lc >= 3 && String.sub lc (String.length lc - 3) 3 = ".md"
  in
  let file = String.lowercase_ascii (basename lc) in
  ends_md && file <> "index.md" && file <> "log.md"

let concept_id_of_path p =
  let n = normalize_page_path p in
  let lc = String.lowercase_ascii n in
  if String.length lc >= 3 && String.sub lc (String.length lc - 3) 3 = ".md"
  then String.sub n 0 (String.length n - 3)
  else n

let title_from_concept_id id =
  let leaf = basename id in
  let b = Buffer.create (String.length leaf) in
  let prev_sep = ref false in
  String.iter
    (fun c ->
      if c = '-' || c = '_' then (
        Buffer.add_char b ' ';
        prev_sep := true)
      else Buffer.add_char b c)
    leaf;
  let s = Buffer.contents b in
  let cap = Buffer.create (String.length s) in
  let at_start = ref true in
  String.iter
    (fun c ->
      if c = ' ' then (
        Buffer.add_char cap ' ';
        at_start := true)
      else if !at_start then (
        Buffer.add_char cap (Char.uppercase_ascii c);
        at_start := false)
      else Buffer.add_char cap c)
    s;
  Buffer.contents cap

(* ------------------------------------------------------------------ *)
(* YAML subset *)

let strip_comment s =
  (* remove a trailing " # comment" outside quotes *)
  let n = String.length s in
  let rec rec_go i in_s in_d =
    if i >= n then s
    else
      let c = s.[i] in
      if in_d then
        if c = '\\' then rec_go (i + 2) false true
        else if c = '"' then rec_go (i + 1) false false
        else rec_go (i + 1) false true
      else if in_s then
        if c = '\'' then rec_go (i + 1) false false else rec_go (i + 1) true false
      else if c = '"' then rec_go (i + 1) false true
      else if c = '\'' then rec_go (i + 1) true false
      else if c = '#' && (i = 0 || s.[i - 1] = ' ' || s.[i - 1] = '\t') then
        String.sub s 0 i
      else rec_go (i + 1) false false
  in
  rec_go 0 false false

let trim s = String.trim s

let unquote s =
  let n = String.length s in
  if n >= 2 && s.[0] = '"' && s.[n - 1] = '"' then
    let buf = Buffer.create n in
    let i = ref 1 in
    while !i < n - 1 do
      if s.[!i] = '\\' && !i + 1 < n - 1 then (
        (match s.[!i + 1] with
        | 'n' -> Buffer.add_char buf '\n'
        | 't' -> Buffer.add_char buf '\t'
        | 'r' -> Buffer.add_char buf '\r'
        | c -> Buffer.add_char buf c);
        i := !i + 2)
      else (
        Buffer.add_char buf s.[!i];
        incr i)
    done;
    Buffer.contents buf
  else if n >= 2 && s.[0] = '\'' && s.[n - 1] = '\'' then
    String.concat "'" (String.split_on_char '\'' (String.sub s 1 (n - 2)))
  else s

let rec parse_scalar s =
  let s = trim s in
  match s with
  | "" | "~" | "null" | "Null" | "NULL" -> `Null
  | "true" | "True" | "TRUE" -> `Bool true
  | "false" | "False" | "FALSE" -> `Bool false
  | _ ->
      let n = String.length s in
      if n >= 2 && (s.[0] = '"' || s.[0] = '\'') && s.[n - 1] = s.[0] then
        `String (unquote s)
      else if n >= 2 && s.[0] = '[' && s.[n - 1] = ']' then
        let inner = String.sub s 1 (n - 2) in
        if trim inner = "" then `List []
        else
          let items = split_flow inner in
          `List (List.map parse_scalar items)
      else
        match int_of_string_opt s with
        | Some i -> `Int i
        | None -> (
            match float_of_string_opt s with
            | Some f when String.exists (fun c -> c = '.' || c = 'e' || c = 'E') s ->
                `Float f
            | _ -> `String s)

and split_flow inner =
  let parts = ref [] in
  let buf = Buffer.create 16 in
  let n = String.length inner in
  let in_s = ref false in
  let in_d = ref false in
  let i = ref 0 in
  while !i < n do
    let c = inner.[!i] in
    if !in_d then (
      Buffer.add_char buf c;
      if c = '\\' && !i + 1 < n then (
        incr i;
        Buffer.add_char buf inner.[!i])
      else if c = '"' then in_d := false)
    else if !in_s then (
      Buffer.add_char buf c;
      if c = '\'' then in_s := false)
    else if c = '"' then (
      in_d := true;
      Buffer.add_char buf c)
    else if c = '\'' then (
      in_s := true;
      Buffer.add_char buf c)
    else if c = ',' then (
      parts := Buffer.contents buf :: !parts;
      Buffer.clear buf)
    else Buffer.add_char buf c;
    incr i
  done;
  parts := Buffer.contents buf :: !parts;
  List.rev !parts

let count_indent line =
  let n = String.length line in
  let i = ref 0 in
  while !i < n && line.[!i] = ' ' do
    incr i
  done;
  !i

(** Split "key: value" at the first top-level ':' followed by space or end. *)
let split_key line =
  let n = String.length line in
  let rec go i in_s in_d =
    if i >= n then None
    else
      let c = line.[i] in
      if in_d then
        if c = '\\' then go (i + 2) false true
        else if c = '"' then go (i + 1) false false
        else go (i + 1) false true
      else if in_s then
        if c = '\'' then go (i + 1) false false else go (i + 1) true false
      else if c = '"' then go (i + 1) false true
      else if c = '\'' then go (i + 1) true false
      else if c = ':' && (i + 1 = n || line.[i + 1] = ' ' || line.[i + 1] = '\t')
      then
        Some
          ( unquote (trim (String.sub line 0 i)),
            trim (String.sub line (i + 1) (n - i - 1)) )
      else go (i + 1) false false
  in
  go 0 false false

let parse_yaml text : (Yojson.Safe.t, string) result =
  let raw_lines = String.split_on_char '\n' text in
  let raw_lines =
    List.map
      (fun l ->
        let l =
          if String.length l > 0 && l.[String.length l - 1] = '\r' then
            String.sub l 0 (String.length l - 1)
          else l
        in
        strip_comment l)
      raw_lines
  in
  (* keep (indent, content) for non-blank lines *)
  let lines =
    List.filter_map
      (fun l ->
        let t = trim l in
        if t = "" then None else Some (count_indent l, t))
      raw_lines
  in
  let arr = Array.of_list lines in
  let len = Array.length arr in
  let error = ref None in
  let fail msg = if !error = None then error := Some msg in
  let rec parse_block (idx : int) (indent : int) : Yojson.Safe.t * int =
    if idx >= len then (`Null, idx)
    else
      let ind, content = arr.(idx) in
      if ind < indent then (`Null, idx)
      else if String.length content > 0 && content.[0] = '-' then parse_list idx ind
      else parse_map idx ind
  and parse_list (idx : int) (indent : int) : Yojson.Safe.t * int =
    let items = ref [] in
    let i = ref idx in
    while !i < len && fst arr.(!i) = indent && (let _, c = arr.(!i) in String.length c > 0 && c.[0] = '-') do
      let _, content = arr.(!i) in
      let after = trim (String.sub content 1 (String.length content - 1)) in
      if after = "" then (
        incr i;
        let v, next = parse_block !i (indent + 1) in
        items := v :: !items;
        i := next)
      else if String.length after > 0 && after.[0] = '[' then (
        items := parse_scalar after :: !items;
        incr i)
      else
        match split_key after with
        | Some (k, v) when not (String.length after > 0 && (after.[0] = '"' || after.[0] = '\'')) ->
            (* a map item inside a list: "- key: value" *)
            let base_indent = indent + 2 in
            let first : string * Yojson.Safe.t = (k, parse_scalar v) in
            incr i;
            let pairs : (string * Yojson.Safe.t) list ref = ref [ first ] in
            while !i < len && fst arr.(!i) > indent do
              let ind2, c2 = arr.(!i) in
              if ind2 = base_indent then (
                match split_key c2 with
                | Some (k2, v2) ->
                    if v2 = "" then (
                      incr i;
                      let nested, next = parse_block !i (ind2 + 1) in
                      pairs := (k2, nested) :: !pairs;
                      i := next)
                    else (
                      pairs := (k2, parse_scalar v2) :: !pairs;
                      incr i)
                | None ->
                    fail "yaml: unexpected line in list map";
                    incr i)
              else (
                fail "yaml: bad indentation in list map";
                incr i)
            done;
            let pairs = List.rev !pairs in
            (* resolve nested "" values *)
            items := `Assoc (List.map (fun (k, v) -> (k, if v = `String "" then `Null else v)) pairs) :: !items
        | _ ->
            items := parse_scalar after :: !items;
            incr i
    done;
    (`List (List.rev !items), !i)
  and parse_map (idx : int) (indent : int) : Yojson.Safe.t * int =
    let pairs = ref [] in
    let i = ref idx in
    while !i < len && fst arr.(!i) = indent do
      let _, content = arr.(!i) in
      match split_key content with
      | None ->
          fail ("yaml: expected key: value, got: " ^ content);
          incr i
      | Some (k, v) ->
          if v = "" then (
            incr i;
            if !i < len && fst arr.(!i) > indent then (
              let nested, next = parse_block !i (fst arr.(!i)) in
              pairs := (k, nested) :: !pairs;
              i := next)
            else if !i < len && fst arr.(!i) = indent && (let _, c = arr.(!i) in String.length c > 0 && c.[0] = '-') then (
              let nested, next = parse_list !i indent in
              pairs := (k, nested) :: !pairs;
              i := next)
            else pairs := (k, `Null) :: !pairs)
          else (
            pairs := (k, parse_scalar v) :: !pairs;
            incr i)
    done;
    (`Assoc (List.rev !pairs), !i)
  in
  if len = 0 then Ok (`Assoc [])
  else
    let v, _ = parse_map 0 (fst arr.(0)) in
    match !error with Some m -> Error m | None -> Ok v

(* ------------------------------------------------------------------ *)
(* Frontmatter *)

let split_frontmatter content =
  let starts_dashes s = String.length s >= 3 && String.sub s 0 3 = "---" in
  if not (starts_dashes content) then None
  else
    let n = String.length content in
    let line_end i =
      match String.index_from_opt content i '\n' with Some j -> j | None -> n
    in
    let first_end = line_end 0 in
    let first_line = String.trim (String.sub content 0 first_end) in
    if not (String.length first_line >= 3 && String.sub first_line 0 3 = "---" && trim (String.sub first_line 3 (String.length first_line - 3)) = "") then
      None
    else
      (* find closing --- line *)
      let rec find i =
        if i >= n then None
        else
          let e = line_end i in
          let l = String.trim (String.sub content i (e - i)) in
          if String.length l >= 3 && String.sub l 0 3 = "---" && trim (String.sub l 3 (String.length l - 3)) = "" then
            Some (i, e)
          else find (e + 1)
      in
      match find (first_end + 1) with
      | None -> None
      | Some (close_start, close_end) ->
          let yaml = String.sub content (first_end + 1) (close_start - first_end - 1) in
          let body_start = if close_end < n then close_end + 1 else n in
          let body = if body_start >= n then "" else String.sub content body_start (n - body_start) in
          (match parse_yaml yaml with
          | Ok (`Assoc _ as j) -> Some (j, body)
          | _ -> None)

(* ------------------------------------------------------------------ *)
(* Edges *)

let external_ref value =
  (* scheme:... *)
  match String.index_opt value ':' with
  | None -> false
  | Some i ->
      let head = String.sub value 0 i in
      String.length head >= 1
      && (let c = Char.lowercase_ascii head.[0] in
          c >= 'a' && c <= 'z')
      && String.for_all
           (fun c ->
             let c = Char.lowercase_ascii c in
             (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c = '+' || c = '.' || c = '-')
           head

let strip_fragment href =
  let stop = match (String.index_opt href '?', String.index_opt href '#') with
    | Some a, Some b -> min a b
    | Some a, None | None, Some a -> a
    | None, None -> String.length href
  in
  String.sub href 0 stop

let normalize_linked_path source_path href =
  let href = strip_fragment href in
  let href = if String.length href > 0 && href.[0] = '/' then href else href in
  let src = normalize_page_path source_path in
  let src_dir =
    match String.rindex_opt src '/' with
    | None -> ""
    | Some i -> String.sub src 0 i
  in
  let joined =
    if String.length href > 0 && href.[0] = '/' then
      let n = String.length href in
      let s = ref 0 in
      while !s < n && href.[!s] = '/' do
        incr s
      done;
      String.sub href !s (n - !s)
    else if src_dir = "" then href
    else src_dir ^ "/" ^ href
  in
  let parts = String.split_on_char '/' joined in
  let stack = ref [] in
  let ok = ref true in
  List.iter
    (fun seg ->
      match seg with
      | "" | "." -> ()
      | ".." -> (match !stack with _ :: rest -> stack := rest | [] -> ok := false)
      | s -> stack := s :: !stack)
    parts;
  if not !ok then None
  else
    match List.rev !stack with
    | [] -> None
    | segs -> Some (String.concat "/" segs)

let resolve_okf_link source_path href =
  let wf = strip_fragment href in
  if wf = "" || (String.length wf > 0 && wf.[0] = '#') || external_ref wf then
    (None, None, Some href)
  else
    match normalize_linked_path source_path wf with
    | None -> (None, None, Some href)
    | Some target_path ->
        let lc = String.lowercase_ascii target_path in
        if String.length lc >= 3 && String.sub lc (String.length lc - 3) 3 = ".md" then
          (Some (concept_id_of_path target_path), Some target_path, None)
        else (None, None, Some href)

let find_citation_section body =
  let lines = String.split_on_char '\n' body in
  let offset = ref 0 in
  let found = ref None in
  List.iter
    (fun line ->
      if !found = None then (
        let t = String.trim line in
        let n = String.length t in
        let k = ref 0 in
        while !k < n && t.[!k] = '#' do
          incr k
        done;
        if !k >= 1 && !k <= 6 && !k < n && t.[!k] = ' ' then
          let rest = String.trim (String.sub t !k (n - !k)) in
          if String.lowercase_ascii rest = "citations" then found := Some !offset);
      offset := !offset + String.length line + 1)
    lines;
  match !found with Some o -> o | None -> max_int

let markdown_edges source_path body =
  let cite_start = find_citation_section body in
  let edges = ref [] in
  let add ~index ~label ~href =
    let target_concept_id, target_path, target_resource = resolve_okf_link source_path href in
    let edge_type = if index >= cite_start then Citation else Markdown_link in
    edges :=
      {
        edge_type;
        target_concept_id;
        target_path;
        target_resource;
        label = (if label = "" then None else Some label);
        metadata = `Assoc [ ("href", `String href) ];
      }
      :: !edges
  in
  (* ![alt](src) images skipped; [label](href) links; ignore code spans/fences *)
  let n = String.length body in
  let i = ref 0 in
  let in_fence = ref false in
  while !i < n do
    let line_start = !i in
    let line_end = match String.index_from_opt body line_start '\n' with Some j -> j | None -> n in
    let line = String.sub body line_start (line_end - line_start) in
    let lt = String.trim line in
    if String.length lt >= 3 && (String.sub lt 0 3 = "```" || String.sub lt 0 3 = "~~~") then (
      in_fence := not !in_fence;
      i := line_end + 1)
    else if !in_fence then i := line_end + 1
    else (
      (* scan for inline links in this line *)
      let j = ref line_start in
      while !j < line_end do
        let c = body.[!j] in
        if c = '`' then (
          match String.index_from_opt body (!j + 1) '`' with
          | Some k when k < line_end -> j := k + 1
          | _ -> incr j)
        else if c = '[' && (!j = line_start || body.[!j - 1] <> '!') then (
          match String.index_from_opt body (!j + 1) ']' with
          | Some close when close < line_end && close + 1 < line_end && body.[close + 1] = '(' ->
              let label = String.sub body (!j + 1) (close - !j - 1) in
              let k = ref (close + 2) in
              while !k < line_end && body.[!k] <> ')' && body.[!k] <> ' ' && body.[!k] <> '\t' do
                incr k
              done;
              let href = String.sub body (close + 2) (!k - close - 2) in
              let k2 = ref !k in
              while !k2 < line_end && body.[!k2] <> ')' do
                incr k2
              done;
              if !k2 < line_end then (
                add ~index:!j ~label:(trim label) ~href;
                j := !k2 + 1)
              else incr j
          | _ -> incr j)
        else incr j;
      done;
      i := line_end + 1)
  done;
  List.rev !edges

let reference_values j key =
  let lookup k = match j with `Assoc fields -> List.assoc_opt k fields | _ -> None in
  let v = match lookup key with Some x -> Some x | None -> lookup (String.map (fun c -> if c = '_' then '-' else c) key) in
  match v with
  | Some (`String s) when trim s <> "" -> [ trim s ]
  | Some (`List items) ->
      List.filter_map
        (function `String s when trim s <> "" -> Some (trim s) | _ -> None)
        items
  | _ -> []

let reference_edges source_path frontmatter edge_type key =
  List.map
    (fun href ->
      let target_concept_id, target_path, target_resource = resolve_okf_link source_path href in
      {
        edge_type;
        target_concept_id;
        target_path;
        target_resource;
        label = None;
        metadata = `Assoc [ ("href", `String href) ];
      })
    (reference_values frontmatter key)

(* ------------------------------------------------------------------ *)
(* Library edges (libraryEdges.ts) *)

let library_resolve reference =
  let ref_ = trim reference in
  let kind_path = function
    | "plan" -> Some "plans"
    | "decision" -> Some "decisions"
    | "evaluation" -> Some "evaluations"
    | "doc" -> Some ""
    | _ -> None
  in
  let allowed_id c =
    (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
    || c = '.' || c = '_' || c = '/' || c = '-'
  in
  match String.index_opt ref_ ':' with
  | Some i when i > 0 ->
      let kind = String.sub ref_ 0 i in
      let id = String.sub ref_ (i + 1) (String.length ref_ - i - 1) in
      (match kind_path kind with
      | Some "" when id <> "" && String.for_all allowed_id id -> (Some id, Some (id ^ ".md"), None)
      | Some prefix when id <> "" && String.for_all allowed_id id ->
          let cid = prefix ^ "/" ^ id in
          (Some cid, Some (cid ^ ".md"), None)
      | _ -> (None, None, if ref_ = "" then None else Some ref_))
  | _ -> (None, None, if ref_ = "" then None else Some ref_)

let as_list = function
  | `String s -> [ s ]
  | `List items -> List.filter_map (function `String s -> Some s | _ -> None) items
  | _ -> []

let library_edges frontmatter =
  let edges = ref [] in
  let add edge_type reference metadata =
    let target_concept_id, target_path, target_resource = library_resolve reference in
    if target_concept_id <> None || target_resource <> None then
      edges :=
        {
          edge_type;
          target_concept_id;
          target_path;
          target_resource;
          label = Some reference;
          metadata;
        }
        :: !edges
  in
  let field k = match frontmatter with `Assoc fields -> List.assoc_opt k fields | _ -> None in
  (match field "supersedes" with Some v -> List.iter (fun r -> add Supersedes r (`Assoc [])) (as_list v) | None -> ());
  (match field "depends_on" with Some v -> List.iter (fun r -> add Depends_on r (`Assoc [])) (as_list v) | None -> ());
  (match field "relaxes" with
  | Some (`String s) when trim s <> "" ->
      let s = trim s in
      edges :=
        { edge_type = Relaxes; target_concept_id = None; target_path = None; target_resource = Some s; label = Some s; metadata = `Assoc [] }
        :: !edges
  | _ -> ());
  (match field "links" with
  | Some (`Assoc links) ->
      List.iter
        (fun (kind, v) ->
          List.iter (fun r -> add Library_link r (`Assoc [ ("linkKind", `String kind) ])) (as_list v))
        links
  | _ -> ());
  List.rev !edges

(* ------------------------------------------------------------------ *)
(* Parse *)

let optional_string = function
  | `String s when trim s <> "" -> Some (trim s)
  | _ -> None

let parse_tags v =
  match v with
  | `Null -> Some []
  | `List items ->
      let tags = List.map optional_string items in
      if List.for_all (fun t -> t <> None) tags then Some (List.filter_map Fun.id tags)
      else None
  | _ -> None

let parse ~path ~content =
  let normalized = normalize_page_path path in
  if not (is_concept_path normalized) then
    { is_concept_path = false; concept = None; issues = [ { code = "not_concept_path"; message = "Reserved OKF filenames are not concept documents" } ] }
  else
    match split_frontmatter content with
    | None ->
        { is_concept_path = true; concept = None; issues = [ { code = "missing_frontmatter"; message = "OKF concept documents must begin with YAML frontmatter" } ] }
    | Some (frontmatter, body) ->
        let field k = match frontmatter with `Assoc fields -> List.assoc_opt k fields | _ -> None in
        let issues = ref [] in
        let concept_type = match field "type" with Some v -> optional_string v | None -> None in
        if concept_type = None then
          issues := { code = "missing_type"; message = "OKF concept frontmatter must include a non-empty type field" } :: !issues;
        let tags = match field "tags" with Some v -> parse_tags v | None -> Some [] in
        if tags = None then
          issues := { code = "invalid_tags"; message = "OKF concept tags must be a YAML list of strings when present" } :: !issues;
        (match concept_type, tags with
        | Some t, Some tags ->
            let concept_id = concept_id_of_path normalized in
            let title =
              match field "title" with Some v -> (match optional_string v with Some s -> s | None -> title_from_concept_id concept_id) | None -> title_from_concept_id concept_id
            in
            let description = match field "description" with Some v -> optional_string v | None -> None in
            let resource = match field "resource" with Some v -> optional_string v | None -> None in
            let edges =
              markdown_edges normalized body
              @ reference_edges normalized frontmatter Derived_from "derived_from"
              @ reference_edges normalized frontmatter Promoted_from "promoted_from"
              @ library_edges frontmatter
            in
            let concept =
              { concept_id; path = normalized; type_ = t; title; description; resource; tags; frontmatter; body; edges }
            in
            { is_concept_path = true; concept = Some concept; issues = List.rev !issues }
        | _ -> { is_concept_path = true; concept = None; issues = List.rev !issues })

(* ------------------------------------------------------------------ *)
(* Glossary *)

let glossary_terms content =
  let lines = String.split_on_char '\n' content in
  let seen = Hashtbl.create 64 in
  let out = ref [] in
  let add term =
    let term = trim term in
    if term <> "" && not (Hashtbl.mem seen term) && List.length !out < 400 then (
      Hashtbl.add seen term ();
      out := term :: !out)
  in
  List.iter
    (fun line ->
      let t = trim line in
      (* bold term opening a table row or a list item *)
      let candidate =
        if String.length t > 0 && (t.[0] = '|' || t.[0] = '-' || t.[0] = '*' || t.[0] = '+') then
          let rest =
            if t.[0] = '|' then trim (String.sub t 1 (String.length t - 1))
            else trim (String.sub t 1 (String.length t - 1))
          in
          Some rest
        else None
      in
      match candidate with
      | Some rest when String.length rest >= 2 && rest.[0] = '*' && rest.[1] = '*' -> (
          match String.index_from_opt rest 2 '*' with
          | Some k ->
              (* **bold** *)
              let term = String.sub rest 2 (k - 2) in
              if k + 1 < String.length rest && rest.[k + 1] = '*' then add term
          | None -> ())
      | _ -> ())
    lines;
  List.rev !out
