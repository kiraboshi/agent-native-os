(** Scoped constitution: the scope tree (scopes.yaml), effective-set
    resolution, policy guards and ruling metadata.

    Port of rulings' src/lib/scopes.mjs (prototype). See the rulings repo's
    docs/design/scoped-constitution.md. *)

open Util

type scope_entry = {
  owner : string;
  parent : string option;
  approvers : string list;
}

type tree = { scopes : (string * scope_entry) list }

let scopes_file = "scopes.yaml"
let default_max_depth = 6
let types = [ "law"; "ruling"; "amendment" ]
let policies = [ "immutable"; "narrowable"; "overridable" ]
let policy_rank = function "immutable" -> 3 | "narrowable" -> 2 | "overridable" -> 1 | _ -> 0

(* ---------- minimal YAML subset (mappings, lists, scalars) ---------- *)


let rec parse_scalar (raw : string) : Yojson.Safe.t =
  let s = trim raw in
  if s = "" || s = "null" || s = "~" then `Null
  else if s = "true" then `Bool true
  else if s = "false" then `Bool false
  else if String.length s >= 2 && s.[0] = '"' && s.[String.length s - 1] = '"' then (
    match Yojson.Safe.from_string s with j -> j | exception _ -> `String (String.sub s 1 (String.length s - 2)))
  else if String.length s >= 2 && s.[0] = '\'' && s.[String.length s - 1] = '\'' then
    `String (String.sub s 1 (String.length s - 2) |> String.split_on_char '\'' |> String.concat "'")
  else if s.[0] = '[' && s.[String.length s - 1] = ']' then
    let inner = String.sub s 1 (String.length s - 2) |> trim in
    if inner = "" then `List [] else `List (String.split_on_char ',' inner |> List.map parse_scalar)
  else if s.[0] = '{' && s.[String.length s - 1] = '}' then (
    (* inline JSON-ish map: { "k": v, ... } *)
    try Yojson.Safe.from_string s with _ -> `String s)
  else (
    match int_of_string_opt s with
    | Some n -> `Int n
    | None -> ( match float_of_string_opt s with Some f when String.contains s '.' -> `Float f | _ -> `String s))

let indent_of (l : string) : int =
  let n = String.length l in
  let rec go i = if i < n && l.[i] = ' ' then go (i + 1) else i in
  go 0

let strip_comment (l : string) : string =
  let n = String.length l in
  let rec go i =
    if i >= n then l
    else if l.[i] = '#' && (i = 0 || l.[i - 1] = ' ' || l.[i - 1] = '\t') then String.sub l 0 i
    else go (i + 1)
  in
  let r = go 0 in
  if trim r = "" then "" else r

(** Parse the YAML subset used by scopes.yaml: nested mappings, "- " lists,
    quoted keys, inline lists, JSON-ish inline maps. *)
let parse_yaml (src : string) : Yojson.Safe.t =
  let raw_lines = split_lines src |> List.map strip_comment |> List.filter (fun l -> trim l <> "") in
  let lines = Array.of_list (List.map (fun l -> (l, indent_of l)) raw_lines) in
  let n = Array.length lines in
  let pos = ref 0 in
  let line_at i = fst lines.(i) in
  let ind_at i = snd lines.(i) in
  let is_item i = starts_with ~prefix:"- " (trim (line_at i)) in
  let rec parse_block indent =
    if !pos >= n then `Null
    else if is_item !pos then parse_list indent
    else parse_map indent
  and parse_list indent =
    let arr = ref [] in
    while !pos < n && ind_at !pos = indent && is_item !pos do
      let raw = trim (line_at !pos) in
      let item = String.sub raw 2 (String.length raw - 2) in
      incr pos;
      if Util.contains item ":" then (
        lines.(!pos - 1) <- (String.make (indent + 2) ' ' ^ item, indent + 2);
        decr pos;
        arr := parse_map (indent + 2) :: !arr)
      else arr := parse_scalar item :: !arr
    done;
    `List (List.rev !arr)
  and parse_map indent =
    let fields = ref [] in
    while !pos < n && ind_at !pos = indent && not (is_item !pos) do
      let line = trim (line_at !pos) in
      let key, rest =
        if String.length line > 0 && line.[0] = '"' then
          match String.index_from_opt line 1 '"' with
          | Some j ->
              let k = String.sub line 0 (j + 1) in
              let k = match Yojson.Safe.from_string k with `String s -> s | _ -> String.sub k 1 (String.length k - 2) in
              let r = String.sub line (j + 1) (String.length line - j - 1) in
              let r = if String.length r > 0 && r.[0] = ':' then String.sub r 1 (String.length r - 1) else r in
              (k, trim r)
          | None -> failwith (Printf.sprintf "scopes.yaml: cannot parse line \"%s\"" line)
        else
          match String.index_opt line ':' with
          | Some i ->
              let k = String.sub line 0 i |> trim in
              let r = String.sub line (i + 1) (String.length line - i - 1) in
              (k, trim r)
          | None -> failwith (Printf.sprintf "scopes.yaml: cannot parse line \"%s\"" line)
      in
      incr pos;
      let v =
        if rest <> "" then parse_scalar rest
        else if !pos < n && ind_at !pos > indent then parse_block (ind_at !pos)
        else `Null
      in
      fields := (key, v) :: !fields
    done;
    `Assoc (List.rev !fields)
  in
  parse_block 0

let entry_of_yojson (j : Yojson.Safe.t) : scope_entry =
  let owner = match Json.string_opt "owner" j with Some s -> s | None -> "" in
  let parent = match Json.member_opt "parent" j with Some (`String s) -> Some s | _ -> None in
  let approvers =
    match Json.member_opt "approvers" j with
    | Some (`List l) -> List.filter_map (function `String s -> Some s | _ -> None) l
    | _ -> []
  in
  { owner; parent; approvers }

let load_scopes (root : string) : tree =
  let p = Filename.concat root scopes_file in
  if not (file_exists p) then { scopes = [] }
  else
    match parse_yaml (read_file p) with
    | `Assoc fields -> (
        match List.assoc_opt "scopes" fields with
        | Some (`Assoc scs) -> { scopes = List.map (fun (k, v) -> (k, entry_of_yojson v)) scs }
        | _ -> { scopes = [] })
    | _ -> { scopes = [] }

let scope_names (t : tree) : string list = List.map fst t.scopes
let entry_of t name = List.assoc_opt name t.scopes
let parent_of t name = match entry_of t name with Some e -> e.parent | None -> None

let scope_chain (t : tree) (name : string) : string list =
  if entry_of t name = None then failwith (Printf.sprintf "unknown scope \"%s\"" name);
  let rec go acc seen cur =
    if List.mem cur seen then failwith (Printf.sprintf "scope cycle at \"%s\"" cur);
    match entry_of t cur with
    | None -> failwith (Printf.sprintf "scope \"%s\" names missing parent" cur)
    | Some e -> (
        let acc = cur :: acc in
        match e.parent with None -> acc | Some p -> go acc (cur :: seen) p)
  in
  go [] [] name

let is_under (t : tree) (name : string) (ancestor : string) : bool =
  try List.mem ancestor (scope_chain t name) with _ -> false

let max_depth (root : string) : int =
  let p = Filename.concat root "rulings.config.json" in
  if not (file_exists p) then default_max_depth
  else
    match Yojson.Safe.from_string (read_file p) with
    | `Assoc fields -> (
        match List.assoc_opt "maxScopeDepth" fields with Some (`Int n) when n > 0 -> n | _ -> default_max_depth)
    | _ -> default_max_depth
    | exception _ -> default_max_depth

let validate_scopes (t : tree) (root : string) : string list =
  let errors = ref [] in
  let add s = errors := s :: !errors in
  let limit = max_depth root in
  let names = scope_names t in
  if names = [] then []
  else (
    List.iter
      (fun n ->
        match entry_of t n with
        | None -> add (Printf.sprintf "scopes.yaml: scope \"%s\" must be a mapping" n)
        | Some s ->
            if s.owner = "" then add (Printf.sprintf "scopes.yaml: scope \"%s\" needs an owner" n);
            (match s.parent with
            | Some p when entry_of t p = None ->
                add (Printf.sprintf "scopes.yaml: scope \"%s\" names missing parent \"%s\"" n p)
            | _ -> ()))
      names;
    if not (List.mem "root" names) then add "scopes.yaml: the tree needs a root scope named \"root\"";
    List.iter
      (fun n ->
        match scope_chain t n with
        | c -> if List.length c > limit then add (Printf.sprintf "scopes.yaml: scope \"%s\" is deeper than the limit of %d" n limit)
        | exception Failure m -> add ("scopes.yaml: " ^ m))
      names;
    List.rev !errors)

let serialize_scopes (t : tree) : string =
  let b = Buffer.create 256 in
  Buffer.add_string b "version: 1\nscopes:\n";
  List.iter
    (fun (name, s) ->
      Buffer.add_string b (Printf.sprintf "  %s:\n" (Yojson.Safe.to_string (`String name)));
      Buffer.add_string b (Printf.sprintf "    owner: %s\n" (Yojson.Safe.to_string (`String s.owner)));
      Buffer.add_string b
        (match s.parent with
        | Some p -> Printf.sprintf "    parent: %s\n" (Yojson.Safe.to_string (`String p))
        | None -> "    parent: null\n");
      if s.approvers <> [] then
        Buffer.add_string b
          (Printf.sprintf "    approvers: [%s]\n"
             (String.concat ", " (List.map (fun a -> Yojson.Safe.to_string (`String a)) s.approvers))))
    t.scopes;
  Buffer.contents b

let valid_scope_name (name : string) : bool =
  name <> ""
  && (try
        ignore (Str.search_forward (Str.regexp "^[A-Za-z0-9_.-]+\\(:[A-Za-z0-9_.-]+\\)*$") name 0);
        Str.match_end () = String.length name
      with Not_found -> false)

let add_scope (root : string) ~(name : string) ~(parent : string option) ~(owner : string) ~(approvers : string list) : tree =
  if not (valid_scope_name name) then failwith "scope name must be like org:acme or domain:auth";
  if owner = "" then failwith "a scope needs an owner";
  let t = load_scopes root in
  if entry_of t name <> None then failwith (Printf.sprintf "scope \"%s\" already exists" name);
  (match parent with
  | Some p when entry_of t p = None -> failwith (Printf.sprintf "parent scope \"%s\" does not exist" p)
  | _ -> ());
  let t = { scopes = t.scopes @ [ (name, { owner; parent; approvers }) ] } in
  let errs = validate_scopes t root in
  if errs <> [] then failwith (String.concat "\n" errs);
  write_file (Filename.concat root scopes_file) (serialize_scopes t);
  t

(* ---------- ruling metadata ---------- *)

type list_item = { raw : string; id : string; policy : string option }

let split_header (src : string) : string * string =
  if not (starts_with ~prefix:"---\n" src) then ("", src)
  else
    let lines = split_lines src in
    let rec find i = function
      | [] -> ("", src)
      | "---" :: _ ->
          let header = String.concat "\n" (List.filteri (fun j _ -> j >= 1 && j < i) lines) in
          let body = String.concat "\n" (List.filteri (fun j _ -> j > i) lines) in
          (header, body)
      | _ :: rest -> find (i + 1) rest
    in
    match lines with "---" :: rest -> find 1 rest | _ -> ("", src)

let section (body : string) (name : string) : string =
  let re = Str.regexp ("\n## " ^ name ^ "[^\n]*\n") in
  match (try Some (Str.search_forward re body 0) with Not_found -> None) with
  | None -> ""
  | Some _ ->
      let start = Str.match_end () in
      let rest = String.sub body start (String.length body - start) in
      let next = try Some (Str.search_forward (Str.regexp "\n## ") rest 0) with Not_found -> None in
      (match next with Some j -> String.sub rest 0 j | None -> rest)

let list_items (body : string) (heading : string) : list_item list =
  let sec = section body heading in
  split_lines sec
  |> List.filter_map (fun l ->
         let l = trim l in
         if not (starts_with ~prefix:"- " l) then None
         else
           let text = trim (String.sub l 2 (String.length l - 2)) in
           let id = match split_ws text with x :: _ -> x | [] -> "" in
           let id = if String.length id > 0 && id.[0] = '`' then String.sub id 1 (String.length id - 2) else id in
           let policy =
             let re = Str.regexp "policy: *\\([A-Za-z-]+\\)" in
             try
               ignore (Str.search_forward re text 0);
               Some (Str.matched_group 1 text)
             with Not_found -> None
           in
           if id = "" then None else Some { raw = text; id; policy })

let header_field (header : string) (k : string) : string option =
  let re = Str.regexp ("^" ^ k ^ ": *\\(.*\\)$") in
  let h = "\n" ^ header in
  try
    ignore (Str.search_forward re h 0);
    let v = Str.matched_group 1 h |> trim in
    if v = "" then None else Some v
  with Not_found -> None

let rules_block (body : string) : string option =
  let sec = section body "Rules" in
  let open_re = Str.regexp "~~~rulings\n" in
  match (try Some (Str.search_forward open_re sec 0) with Not_found -> None) with
  | None -> None
  | Some _ ->
      let start = Str.match_end () in
      let rest = String.sub sec start (String.length sec - start) in
      let close = Str.regexp "\n~~~" in
      (match (try Some (Str.search_forward close rest 0) with Not_found -> None) with
      | Some i -> Some (String.sub rest 0 i)
      | None -> Some rest)

type meta = {
  name : string;
  path : string;
  status : string;
  scope : string;
  type_ : string;
  policy : string;
  decided : string option;
  decider : string option;
  authority : string option;
  rules_version : int;
  overrides : string list;
  narrows : string list;
  depends_on : string list;
  constrained_by : list_item list;
  supersedes : string list;
  exceptions : list_item list;
  rules : string option;
  body : string;
  src : string;
}

let read_meta (path : string) (_root : string) : meta =
  let src = read_file path in
  let header, body = split_header src in
  let h k = header_field header k in
  let f k d = match h k with Some v -> v | None -> d in
  let items heading = list_items body heading in
  let over = items "Overrides / Narrows" in
  let rules_version = match h "rules" with Some v -> (try int_of_string v with _ -> 0) | None -> 0 in
  {
    name = Filename.remove_extension (Filename.basename path);
    path;
    status = f "status" "";
    scope = f "scope" "root";
    type_ = f "type" "ruling";
    policy = f "policy" "narrowable";
    decided = h "decided";
    decider = h "decider";
    authority = h "authority";
    rules_version;
    overrides = List.filter_map (fun x -> if contains x.raw "overrides:" then Some x.id else None) over;
    narrows = List.filter_map (fun x -> if contains x.raw "narrows:" then Some x.id else None) over;
    depends_on = List.map (fun x -> x.id) (items "Depends on");
    constrained_by = items "Constrained by";
    supersedes = List.map (fun x -> x.id) (items "Supersedes");
    exceptions = items "Exceptions";
    rules = rules_block body;
    body;
    src;
  }

let all_meta_files (rulings_dir : string) : string list =
  walk_files ~pred:(fun p -> ends_with ~suffix:".md" p) rulings_dir |> List.sort String.compare

let all_metas (rulings_dir : string) : meta list =
  all_meta_files rulings_dir |> List.filter_map (fun p -> try Some (read_meta p rulings_dir) with _ -> None)

let is_binding_status (status : string) : bool =
  let s = trim status in
  s = "in force" || s = "conditional" || s = ""

let is_retired_status (status : string) : bool =
  let s = trim status in
  starts_with ~prefix:"superseded by" s || starts_with ~prefix:"overridden by" s

(* ---------- effective constitution ---------- *)

type conflict = { ids : string list; scope : string; reason : string }

type effective = {
  chain : string list;
  effective : meta list;
  laws : meta list;
  rulings : meta list;
  overridden : string list;
  conflicts : conflict list;
}

let resolve_effective (metas : meta list) (tree : tree) (scope_path : string) : effective =
  let chain = scope_chain tree scope_path in
  let rank (m : meta) = match List.find_index (fun s -> s = m.scope) chain with Some i -> i | None -> -1 in
  let in_force = List.filter (fun m -> is_binding_status m.status && List.mem m.scope chain) metas in
  let overridden = ref [] in
  List.iter
    (fun (m : meta) ->
      List.iter
        (fun target ->
          match List.find_opt (fun x -> x.name = target) in_force with
          | Some t when List.mem t.scope chain && t.scope <> m.scope ->
              if t.policy = "immutable" then ()
              else if t.policy = "overridable" && List.mem target m.overrides then overridden := target :: !overridden
              else if t.policy = "narrowable" && List.mem target m.narrows then overridden := target :: !overridden
          | _ -> ())
        (m.overrides @ m.narrows))
    in_force;
  let effective : meta list = List.filter (fun (m : meta) -> not (List.mem m.name !overridden)) in_force in
  let laws : meta list = List.filter (fun (m : meta) -> m.type_ = "law" || m.type_ = "amendment") effective in
  let rulings : meta list = List.filter (fun (m : meta) -> m.type_ = "ruling") effective in
  let conflicts : conflict list ref = ref [] in
  let by_key = Hashtbl.create 16 in
  List.iter
    (fun (m : meta) ->
      let key = m.scope ^ "\000" ^ (match m.decided with Some d -> d | None -> "") in
      let cur = match Hashtbl.find_opt by_key key with Some l -> l | None -> [] in
      Hashtbl.replace by_key key (cur @ [ m ]))
    rulings;
  Hashtbl.iter
    (fun _ group ->
      if List.length group > 1 then
        conflicts :=
          { ids = List.map (fun g -> g.name) group; scope = (List.hd group).scope; reason = "two rulings recorded in the same scope on the same date" }
          :: !conflicts)
    by_key;
  let effective_sorted = List.sort (fun a b -> compare (rank b) (rank a)) (laws @ rulings) in
  {
    chain;
    effective = effective_sorted;
    laws;
    rulings;
    overridden = List.sort_uniq String.compare !overridden;
    conflicts = !conflicts;
  }

(* ---------- policy guards used by record and check ---------- *)

let override_errors (metas : meta list) (tree : tree) (m : meta) : string list =
  let errors = ref [] in
  let add s = errors := s :: !errors in
  List.iter
    (fun (field, ids) ->
      List.iter
        (fun id ->
          match List.find_opt (fun x -> x.name = id) metas with
          | None -> add (Printf.sprintf "%s: %s unknown ruling %s" m.name field id)
          | Some t ->
              if t.scope = m.scope then add (Printf.sprintf "%s: %s %s is in the same scope; use --supersedes" m.name field id)
              else if not (is_under tree m.scope t.scope) then add (Printf.sprintf "%s: %s %s is not in an ancestor scope" m.name field id)
              else (
                if t.policy = "immutable" then add (Printf.sprintf "%s: cannot %s %s: its policy is immutable" m.name field id);
                if field = "overrides" && t.policy <> "overridable" then
                  add (Printf.sprintf "%s: cannot overrides %s: its policy is %s (only overridable)" m.name id t.policy)))
        ids)
    [ ("overrides", m.overrides); ("narrows", m.narrows) ];
  List.rev !errors

let policy_errors (metas : meta list) (m : meta) : string list =
  let errors = ref [] in
  if not (List.mem m.policy policies) then errors := Printf.sprintf "%s: policy must be one of %s" m.name (String.concat ", " policies) :: !errors;
  if m.overrides <> [] && m.policy = "immutable"
     && List.exists (fun id -> match List.find_opt (fun x -> x.name = id) metas with Some t -> t.policy = "narrowable" | None -> false) m.overrides
  then errors := Printf.sprintf "%s: cannot set immutable on an item overriding a narrowable parent" m.name :: !errors;
  List.rev !errors

let law_errors (metas : meta list) (tree : tree) (m : meta) : string list =
  let errors = ref [] in
  if entry_of tree m.scope = None then [ Printf.sprintf "%s: unknown scope \"%s\"" m.name m.scope ]
  else (
    List.iter
      (fun law ->
        if (law.type_ = "law" || law.type_ = "amendment") && is_binding_status law.status
           && is_under tree m.scope law.scope && law.scope <> m.scope
        then (
          if law.policy = "immutable" && m.type_ <> "amendment" then
            errors :=
              Printf.sprintf "%s: scope %s sits under immutable law %s (%s); only an amendment at %s can change it" m.name m.scope law.name law.scope law.scope
              :: !errors))
      metas;
    List.rev !errors)

let owner_of (tree : tree) (scope : string) : string option =
  match entry_of tree scope with Some e -> Some e.owner | None -> None


(** Checks that do not depend on the new ruling's own metadata: amendments
    must name their law, amendments live in the law's own scope, depends-on
    must point at known scopes. Mirrors rulings.mjs check(). *)
let ruling_errors (metas : meta list) (tree : tree) (m : meta) : string list =
  let errors = ref [] in
  let add s = errors := s :: !errors in
  if m.type_ = "amendment" then (
    let law_ids = List.map (fun (x : list_item) -> x.id) m.constrained_by in
    if law_ids = [] then add (Printf.sprintf "%s: an amendment must name the law it amends in ## Constrained by" m.name);
    List.iter
      (fun id ->
        match List.find_opt (fun (x : meta) -> x.name = id) metas with
        | Some law when law.scope <> m.scope ->
            add (Printf.sprintf "%s: amendment of %s must be in the law's own scope (%s)" m.name id law.scope)
        | _ -> ())
      law_ids);
  List.iter
    (fun dep ->
      match List.find_opt (fun (x : meta) -> x.name = dep) metas with
      | Some t when entry_of tree t.scope = None -> add (Printf.sprintf "%s: depends on unknown scope" m.name)
      | _ -> ())
    m.depends_on;
  List.rev !errors
