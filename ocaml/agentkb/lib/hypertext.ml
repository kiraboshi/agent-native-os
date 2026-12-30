(** Hypertext index; see the .mli. *)

type page_input = { path : string; content : string }
type heading = Markdown.heading = { level : int; text : string; anchor : string; line : int }

type doc = {
  path : string;
  title : string option;
  content_hash : string;
  byte_length : int;
  word_count : int;
  heading_count : int;
  headings : Yojson.Safe.t;
}

type resolved = {
  path : string;
  ref : string;
  exists : bool;
  anchor : string option;
  anchor_exists : bool option;
}

type link = {
  source_path : string;
  ordinal : int;
  kind : Markdown.link_kind;
  raw : string;
  label : string option;
  target : string;
  target_knowledge_base : string option;
  target_path : string option;
  target_ref : string option;
  anchor : string option;
  line : int;
  context : string;
  resolved : resolved option;
  resolved_exists : bool;
  resolved_anchor_exists : bool;
}

type entrypoint = {
  path : string;
  title : string option;
  score : float;
  inbound_links : int;
  outbound_links : int;
  heading_count : int;
  unresolved_outbound_links : int;
}

let headings_json (hs : heading list) : Yojson.Safe.t =
  `List
    (List.map
       (fun h ->
         `Assoc
           [
             ("level", `Int h.level);
             ("text", `String h.text);
             ("anchor", `String h.anchor);
             ("line", `Int h.line);
           ])
       hs)

let normalize_document_path value =
  let v = String.map (fun c -> if c = '\\' then '/' else c) value in
  let n = String.length v in
  let s = ref 0 in
  while !s < n && v.[!s] = '/' do
    incr s
  done;
  let v = String.sub v !s (n - !s) in
  let v = if String.length v >= 2 && String.sub v 0 2 = "./" then String.sub v 2 (String.length v - 2) else v in
  if v = "." || v = "" then "index.md" else v

(* OKF frontmatter is YAML between --- fences. Parsed as Markdown, the
   closing --- turns the last YAML line into a setext heading; headings and
   word counts must see the body only. *)
let body_of_content content =
  match Okf.split_frontmatter content with
  | Some (_, body) -> body
  | None -> content

let build_document (input : page_input) =
  let path = normalize_document_path input.path in
  let body = body_of_content input.content in
  let hs = Markdown.headings body in
  let title =
    match List.find_opt (fun h -> h.level = 1) hs with
    | Some h -> Some h.text
    | None -> (match hs with h :: _ -> Some h.text | [] -> None)
  in
  {
    path;
    title;
    content_hash = Content_address.digest_bytes input.content;
    byte_length = String.length input.content;
    word_count = Markdown.word_count body;
    heading_count = List.length hs;
    headings = headings_json hs;
  }

let build_documents (inputs : page_input list) : doc list =
  List.sort (fun (a : doc) (b : doc) -> String.compare a.path b.path) (List.map build_document inputs)

let decode_part s = Ref_parse.decode_segment s

let page_ref kb path anchor =
  let enc = String.concat "/" (List.map Ref_parse.encode_segment (String.split_on_char '/' path)) in
  Printf.sprintf "agentos://knowledge/%s/pages/%s%s" (Ref_parse.encode_segment kb) enc
    (match anchor with None -> "" | Some a -> "#" ^ Ref_parse.encode_segment a)

let split_anchor target =
  match String.index_opt target '#' with
  | None -> (target, None)
  | Some i ->
      let a = decode_part (String.sub target (i + 1) (String.length target - i - 1)) in
      (String.sub target 0 i, if a = "" then None else Some a)

let has_scheme s =
  match String.index_opt s ':' with
  | None -> false
  | Some i ->
      let head = String.sub s 0 i in
      String.length head >= 1
      && (let c = Char.lowercase_ascii head.[0] in
          c >= 'a' && c <= 'z')
      && String.for_all
           (fun c ->
             let c = Char.lowercase_ascii c in
             (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c = '+' || c = '.' || c = '-')
           head

(* parseCrossKnowledgeBaseTarget: arboretum://knowledge/<kb>/pages/<path>,
   or a short kb:path form *)
let parse_cross_kb target =
  let t = String.trim target in
  if String.length t >= 21 && String.sub t 0 21 = "arboretum://knowledge/" then
    let rest = String.sub t 21 (String.length t - 21) in
    let path_part, anchor =
      match String.index_opt rest '#' with
      | None -> (rest, None)
      | Some i ->
          let a = decode_part (String.sub rest (i + 1) (String.length rest - i - 1)) in
          (String.sub rest 0 i, if a = "" then None else Some a)
    in
    (match String.split_on_char '/' path_part with
    | kb :: "pages" :: segs when segs <> [] ->
        Some
          ( decode_part kb,
            normalize_document_path
              (String.concat "/" (List.map decode_part segs)),
            anchor )
    | _ -> None)
  else
    match String.index_opt t ':' with
    | Some i when i > 0 && not (has_scheme t) ->
        let kb = String.sub t 0 i in
        let rest = String.sub t (i + 1) (String.length t - i - 1) in
        let p, anchor = split_anchor rest in
        Some (kb, normalize_document_path (decode_part p), anchor)
    | _ -> None

let normalize_linked_page_paths source_path target_path =
  let decoded = decode_part target_path in
  if decoded = "" then [ source_path ]
  else
    let without_query = match String.index_opt decoded '?' with Some i -> String.sub decoded 0 i | None -> decoded in
    let root_candidate =
      let s = ref 0 in
      let n = String.length without_query in
      while !s < n && without_query.[!s] = '/' do
        incr s
      done;
      normalize_document_path (String.sub without_query !s (n - !s))
    in
    if String.length without_query > 0 && without_query.[0] = '/' then [ root_candidate ]
    else
      let src_dir =
        match String.rindex_opt source_path '/' with
        | None -> ""
        | Some i -> String.sub source_path 0 i
      in
      let relative =
        normalize_document_path
          (if src_dir = "" then without_query else src_dir ^ "/" ^ without_query)
      in
      if
        (String.length without_query >= 2 && String.sub without_query 0 2 = "./")
        || (String.length without_query >= 3 && String.sub without_query 0 3 = "../")
      then [ relative ]
      else
        let l = [ relative ] in
        if root_candidate = relative then l else l @ [ root_candidate ]

let extension p =
  let base = match String.rindex_opt p '/' with Some i -> String.sub p (i + 1) (String.length p - i - 1) | None -> p in
  match String.rindex_opt base '.' with
  | Some i when i > 0 -> Some (String.sub base (i + 1) (String.length base - i - 1))
  | _ -> None

let candidate_paths base =
  let n = normalize_document_path base in
  let ends_slash = String.length base > 0 && base.[String.length base - 1] = '/' in
  let cands = ref [ n ] in
  if ends_slash then (
    cands := !cands @ [ n ^ "index.md"; n ^ "README.md" ]);
  if extension n = None then cands := !cands @ [ n ^ ".md"; n ^ "/index.md"; n ^ "/README.md" ];
  let seen = Hashtbl.create 8 in
  List.filter_map
    (fun c ->
      let c = normalize_document_path c in
      if Hashtbl.mem seen c then None
      else (
        Hashtbl.add seen c ();
        Some c))
    !cands

let normalize_anchor anchor = Markdown.anchor_of_text (decode_part anchor)

let resolve_target_path ~source_path ~raw_target_path ~anchor ~knowledge_base ~docs ~anchors =
  let bases = normalize_linked_page_paths source_path raw_target_path in
  let found =
    List.find_map
      (fun base ->
        List.find_opt (fun c -> Hashtbl.mem docs c) (candidate_paths base))
      bases
  in
  let path =
    match found with
    | Some p -> p
    | None -> (
        match bases with
        | b :: _ -> (match candidate_paths b with c :: _ -> c | [] -> b)
        | [] -> source_path)
  in
  let exists = Hashtbl.mem docs path in
  let normalized_anchor = match anchor with None -> None | Some a -> Some (normalize_anchor a) in
  let anchor_exists =
    match (exists, normalized_anchor) with
    | true, Some a ->
        let set = match Hashtbl.find_opt anchors path with Some s -> s | None -> [] in
        Some (List.mem a set)
    | false, Some _ -> None
    | _, None -> Some true
  in
  { path; ref = page_ref knowledge_base path normalized_anchor; exists; anchor = normalized_anchor; anchor_exists }

let is_file_resource source_path target_path =
  let decoded = decode_part target_path in
  let decoded = match String.index_opt decoded '?' with Some i -> String.sub decoded 0 i | None -> decoded in
  if decoded = "" then false
  else
    let prefixes = [ "/Users/"; "/home/"; "/tmp/"; "/var/"; "/opt/"; "/srv/"; "/etc/" ] in
    if List.exists (fun p -> String.length decoded >= String.length p && String.sub decoded 0 (String.length p) = p) prefixes then true
    else if String.length decoded >= 3 && decoded.[1] = ':' && (decoded.[2] = '\\' || decoded.[2] = '/') then true
    else if decoded.[0] = '/' then false
    else
      let src_dir = match String.rindex_opt source_path '/' with Some i -> String.sub source_path 0 i | None -> "" in
      let joined = if src_dir = "" then decoded else src_dir ^ "/" ^ decoded in
      let parts = String.split_on_char '/' joined in
      let stack = ref [] in
      let escaped = ref false in
      List.iter
        (fun seg ->
          match seg with
          | "" | "." -> ()
          | ".." -> (match !stack with _ :: rest -> stack := rest | [] -> escaped := true)
          | s -> stack := s :: !stack)
        parts;
      !escaped

let build ~knowledge_base inputs =
  let documents : doc list = build_documents inputs in
  let docs = Hashtbl.create (List.length documents + 4) in
  let anchors = Hashtbl.create (List.length documents + 4) in
  List.iter
    (fun (d : doc) ->
      Hashtbl.replace docs d.path ();
      (* anchors from the doc's headings JSON *)
      let hs =
        match d.headings with
        | `List l ->
            List.filter_map (fun j -> Json.string_opt "anchor" j) l
        | _ -> []
      in
      Hashtbl.replace anchors d.path hs)
    documents;
  let links = ref [] in
  List.iter
    (fun (input : page_input) ->
      let source_path = normalize_document_path input.path in
      let ordinal = ref 0 in
      List.iter
        (fun (ml : Markdown.link) ->
          let l =
            if ml.kind = Markdown.External then
              {
                source_path;
                ordinal = !ordinal;
                kind = Markdown.External;
                raw = ml.raw;
                label = (if ml.label = "" then None else Some ml.label);
                target = ml.target;
                target_knowledge_base = None;
                target_path = None;
                target_ref = None;
                anchor = None;
                line = ml.line;
                context = ml.context;
                resolved = None;
                resolved_exists = false;
                resolved_anchor_exists = false;
              }
            else
              match parse_cross_kb ml.target with
              | Some (kb, path, anchor) ->
                  let resolved =
                    if kb = knowledge_base then
                      Some
                        (resolve_target_path ~source_path ~raw_target_path:path ~anchor
                           ~knowledge_base ~docs ~anchors)
                    else None
                  in
                  let kind = if kb = knowledge_base then Markdown.Internal_page else Markdown.Cross_kb in
                  let tp, tr =
                    match resolved with
                    | Some r -> (r.path, r.ref)
                    | None -> (path, page_ref kb path anchor)
                  in
                  {
                    source_path;
                    ordinal = !ordinal;
                    kind;
                    raw = ml.raw;
                    label = (if ml.label = "" then None else Some ml.label);
                    target = ml.target;
                    target_knowledge_base = Some kb;
                    target_path = Some tp;
                    target_ref = Some tr;
                    anchor;
                    line = ml.line;
                    context = ml.context;
                    resolved;
                    resolved_exists = (match resolved with Some r -> r.exists | None -> false);
                    resolved_anchor_exists =
                      (match resolved with Some r -> (match r.anchor_exists with Some b -> b | None -> false) | None -> false);
                  }
              | None ->
                  let path, anchor = split_anchor ml.target in
                  if is_file_resource source_path path then
                    {
                      source_path;
                      ordinal = !ordinal;
                      kind = Markdown.File_resource;
                      raw = ml.raw;
                      label = (if ml.label = "" then None else Some ml.label);
                      target = ml.target;
                      target_knowledge_base = None;
                      target_path = None;
                      target_ref = None;
                      anchor;
                      line = ml.line;
                      context = ml.context;
                      resolved = None;
                      resolved_exists = false;
                      resolved_anchor_exists = false;
                    }
                  else
                    let r =
                      resolve_target_path ~source_path ~raw_target_path:path ~anchor
                        ~knowledge_base ~docs ~anchors
                    in
                    {
                      source_path;
                      ordinal = !ordinal;
                      kind = (if path = "" then Markdown.Same_page_anchor else Markdown.Internal_page);
                      raw = ml.raw;
                      label = (if ml.label = "" then None else Some ml.label);
                      target = ml.target;
                      target_knowledge_base = Some knowledge_base;
                      target_path = Some r.path;
                      target_ref = Some r.ref;
                      anchor;
                      line = ml.line;
                      context = ml.context;
                      resolved = Some r;
                      resolved_exists = r.exists;
                      resolved_anchor_exists =
                        (match r.anchor_exists with Some b -> b | None -> false);
                    }
          in
          links := l :: !links;
          incr ordinal)
        (Markdown.links input.content))
    inputs;
  let links =
    List.sort
      (fun a b ->
        let c = String.compare a.source_path b.source_path in
        if c <> 0 then c
        else
          let c = compare a.line b.line in
          if c <> 0 then c else String.compare a.raw b.raw)
      (List.rev !links)
  in
  let unresolved =
    List.filter
      (fun l ->
        l.kind <> Markdown.External && l.kind <> Markdown.File_resource
        && (l.resolved = None || not l.resolved_exists
           || not l.resolved_anchor_exists))
      links
  in
  (documents, links, unresolved)

let list_links_to ~knowledge_base ~target_path links =
  List.filter
    (fun l ->
      l.target_knowledge_base = Some knowledge_base
      && l.target_path = Some target_path
      && l.resolved_exists)
    links

let entrypoints ~knowledge_base inputs =
  let documents, links, unresolved = build ~knowledge_base inputs in
  let inbound = Hashtbl.create 16 in
  let outbound = Hashtbl.create 16 in
  let unres = Hashtbl.create 16 in
  let incr_tbl tbl k = Hashtbl.replace tbl k (1 + (match Hashtbl.find_opt tbl k with Some n -> n | None -> 0)) in
  List.iter
    (fun l ->
      if l.target_knowledge_base = Some knowledge_base && l.resolved_exists then
        match l.target_path with Some tp -> incr_tbl inbound tp | None -> ())
    links;
  List.iter (fun l -> incr_tbl outbound l.source_path) links;
  List.iter (fun l -> incr_tbl unres l.source_path) unresolved;
  let get tbl k = match Hashtbl.find_opt tbl k with Some n -> n | None -> 0 in
  let eps =
    List.map
      (fun (d : doc) ->
        let i = get inbound d.path in
        let o = get outbound d.path in
        let u = get unres d.path in
        let score =
          (float_of_int i *. 5.) +. (float_of_int o *. 1.5)
          +. float_of_int (min d.heading_count 20)
          -. (float_of_int u *. 3.)
        in
        let score = Float.round (score *. 1000.) /. 1000. in
        {
          path = d.path;
          title = d.title;
          score;
          inbound_links = i;
          outbound_links = o;
          heading_count = d.heading_count;
          unresolved_outbound_links = u;
        })
      documents
  in
  List.sort
    (fun (a : entrypoint) (b : entrypoint) ->
      let c = Float.compare b.score a.score in
      if c <> 0 then c
      else
        let c = compare b.inbound_links a.inbound_links in
        if c <> 0 then c
        else
          let c = compare b.outbound_links a.outbound_links in
          if c <> 0 then c else String.compare a.path b.path)
    eps
