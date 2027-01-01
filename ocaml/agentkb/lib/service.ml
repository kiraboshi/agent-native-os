(** The knowledge service core. See the .mli for the contract.

    Written against [Store_sig.S] as a functor; the pure core modules
    ([Content_address], [Query], [Extractor], [Hypertext], [Discovery],
    [Markdown], [Okf], [Git_source], [Memory_source]) do the computation. *)

(* ---- limits (spec §5.2.3, §5.3) ---- *)

let fresh_interval_seconds = 60.
let search_default = 20
let search_max = 100
let search_all_default = 50
let search_all_default_memory = 60
let per_kb_default = 5
let per_kb_default_memory = 8
let per_kb_max = 50
let read_default_bytes = 49152
let read_min_bytes = 1024
let read_max_bytes = 524288
let graph_max_concepts = 500
let graph_max_edges = 2000
let entrypoints_default = 10
let entrypoints_max = 100
let unresolved_default = 100
let unresolved_max = 500
let pages_default = 300
let pages_max = 300
let rebuild_batch_pages = 200
let retire_grace_seconds = 60.

let ( let* ) = Result.bind

let clamp n ~min ~max = if n < min then min else if n > max then max else n

let opt_int n ~default ~min ~max =
  match n with None -> default | Some n -> clamp n ~min ~max

(* ---- JSON helpers ---- *)

let opt_string = function Some s -> `String s | None -> `Null
let opt_int_j = function Some n -> `Int n | None -> `Null
let opt_float = function Some f -> `Float f | None -> `Null

(* ---- base and area ---- *)

let area_of (b : Store_sig.base) =
  match b.source_mode with "session" -> "turns" | _ -> "pages"

let is_memory (b : Store_sig.base) = b.source_mode = "session"

let knowledge_class_of (b : Store_sig.base) =
  if is_memory b then "memory" else "knowledge"

let bm25_index_name (base_id : string) (generation : int) : string =
  let kb =
    String.lowercase_ascii base_id |> String.to_seq
    |> Seq.filter (fun c -> (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9'))
    |> String.of_seq
  in
  Printf.sprintf "ix_kn_bm25t_%s_g%d" kb generation

(* ---- URIs (agentos:// canonical; decodex:// accepted input) ---- *)

let page_ref (kb : string) (path : string) : string =
  let encoded =
    String.split_on_char '/' path |> List.map Ref_parse.encode_segment
    |> String.concat "/"
  in
  Printf.sprintf "agentos://knowledge/%s/pages/%s"
    (Ref_parse.encode_segment kb) encoded

let page_ref_anchor (kb : string) (path : string) (anchor : string option) =
  match anchor with
  | Some a -> page_ref kb path ^ "#" ^ Ref_parse.encode_segment a
  | None -> page_ref kb path

let memory_turn_ref (base : string) (path : string) : string =
  Printf.sprintf "agentos://memory/%s/%s" (Ref_parse.encode_segment base) path

let memory_turn_handle (path : string) : string option =
  match String.split_on_char '/' path with
  | [ "threads"; thread_id; turn ]
    when String.length turn > 5 && String.sub turn 0 5 = "turn-" ->
      let n = String.sub turn 5 (String.length turn - 5) in
      if n <> "" && String.for_all (fun c -> c >= '0' && c <= '9') n then
        Some (Printf.sprintf "thread:%s#turn-%s" thread_id n)
      else None
  | _ -> None

let turn_number (path : string) : int option =
  match String.split_on_char '/' path with
  | [ "threads"; _; turn ]
    when String.length turn > 5 && String.sub turn 0 5 = "turn-" ->
      int_of_string_opt (String.sub turn 5 (String.length turn - 5))
  | _ -> None

let address_of_hash (hash : string) : string option =
  Content_address.address_of_hash hash

let with_content_address ref_ (address : string option) : string =
  Content_address.with_content_address ref_ address

(* ---- bounded content ---- *)

let utf8_prefix (s : string) (limit : int) : string =
  if String.length s <= limit then s
  else
    let cut = max 0 limit in
    let rec back i =
      if i <= 0 then 0
      else
        let c = Char.code s.[i] in
        if c land 0xC0 = 0x80 then back (i - 1) else i
    in
    let i = back cut in
    String.sub s 0 i

let bounded_content ?(marker = false) (content : string) (max_bytes : int option) :
    string * bool * int =
  let limit =
    opt_int max_bytes ~default:read_default_bytes ~min:read_min_bytes
      ~max:read_max_bytes
  in
  let n = String.length content in
  if n <= limit then (content, false, n)
  else
    let prefix = utf8_prefix content limit in
    let cut = if marker then prefix ^ "\n…[truncated]" else prefix in
    (cut, true, n)

(* ---- title (first Markdown heading, else the file name) ---- *)

let heading_re = Str.regexp "^#{1,6}[ \t]+\\(.+\\)[ \t]*$"

let title_of (path : string) (content : string) : string =
  let lines = String.split_on_char '\n' content in
  let line_title line =
    let line = String.trim line in
    if Str.string_match heading_re line 0 then
      let t = String.trim (Str.matched_group 1 line) in
      let rec strip s =
        if String.length s > 0 && s.[String.length s - 1] = '#' then
          strip (String.sub s 0 (String.length s - 1))
        else String.trim s
      in
      let t = strip t in
      if t = "" then None else Some t
    else None
  in
  match List.find_map line_title lines with
  | Some t -> t
  | None -> (
      let base = Filename.basename path in
      let base = try Filename.chop_extension base with Invalid_argument _ -> base in
      match base with "" -> path | _ -> base)

(* ---- base config accessors ---- *)

let last_fresh : (string, float) Hashtbl.t = Hashtbl.create 16

let repo_root_of_base (b : Store_sig.base) : string option =
  Json.string_opt "repoRoot" b.source_config

let ref_of_base (b : Store_sig.base) : string option =
  Json.string_opt "ref" b.source_config

(* A base's Git path: "" means the whole repository.  A source_config without
   a "path" is a whole-repository base (the default since the whole-repo
   registration); older registrations that recorded "docs" keep it. *)
let path_of_base (b : Store_sig.base) : string =
  Option.value (Json.string_opt "path" b.source_config) ~default:""

(* ---- ownership and capability checks ---- *)

let is_human_principal (id : string) : bool =
  String.length id > 6 && String.sub id 0 6 = "human:"

(** The memory owner a token acts as: its [memory_owner], else its own
    principal when it is a human (the default human-owned memory). *)
let memory_owner_of (tok : Store_sig.token) : string option =
  match tok.memory_owner with
  | Some o -> Some o
  | None -> if is_human_principal tok.principal_id then Some tok.principal_id else None

let has_cap (tok : Store_sig.token) (cap : Store_sig.capability) : bool =
  Token.has tok cap

(** Capability check for a read: [read] for libraries, [memory] for memory. *)
let check_base_access (tok : Store_sig.token) (b : Store_sig.base) :
    (unit, Err.t) result =
  if b.removed_at <> None then
    Error (Err.make Err.Unknown_base ("base was removed: " ^ b.name))
  else if is_memory b then
    if not (has_cap tok Store_sig.Memory) then
      Error
        (Err.make Err.Memory_not_permitted
           "memory bases need the memory capability")
    else Ok ()
  else if not (has_cap tok Store_sig.Read) then
    Error
      (Err.make (Err.Capability_required "read")
         "this operation needs the read capability")
  else
    match b.project_id with
    | Some pid when not (Token.in_scope tok ~project_id:pid) ->
        Error
          (Err.make (Err.Capability_required "read")
             ("project " ^ pid ^ " is outside this token's scope"))
    | _ -> Ok ()

(* ---- content ledger ---- *)

let ledger_row ~(b : Store_sig.base) ~(path : string) ~(revision : string)
    ~(address : string) ~(unit_ : string) ~(anchor : string option)
    ~(git_object : string option) ~(now : float) : Store_sig.ledger_row =
  {
    address;
    knowledge_base = b.name;
    path;
    anchor;
    unit = unit_;
    first_revision = Some revision;
    last_revision = Some revision;
    git_object;
    first_seen_at = now;
    last_seen_at = now;
  }

let page_ledger_rows ~(b : Store_sig.base) ~(revision : string) ~(now : float)
    (f : Git_source.file) : Store_sig.ledger_row list =
  let page =
    ledger_row ~b ~path:f.path ~revision ~address:("sha256:" ^ f.content_hash)
      ~unit_:"page" ~anchor:None ~git_object:(Some f.git_object) ~now
  in
  let sections =
    if Filename.check_suffix f.path ".md" then
      List.map
        (fun (anchor, address) ->
          ledger_row ~b ~path:f.path ~revision ~address ~unit_:"section"
            ~anchor:(Some anchor) ~git_object:(Some f.git_object) ~now)
        (Content_address.section_addresses f.content)
    else []
  in
  page :: sections

(* ---- discovery helpers ---- *)

let glossary_terms (pages : (string * string) list) : string list =
  match List.assoc_opt "terminology.md" pages with
  | Some content -> Okf.glossary_terms content
  | None -> []

let snapshot_of_candidates ~(extractor : Extractor.extractor) ~page_count
    ~glossary (candidates : Store_sig.phrase_candidate list) : Store_sig.snapshot =
  Discovery.build
    {
      extractor_version = extractor.version;
      config_hash = extractor.config_hash;
      content_revision = None;
      page_count;
      glossary;
      candidates = candidates;
    }

(* ---- validation (K13) ---- *)

let unresolved_limit previous =
  match previous with
  | None -> None
  | Some prev -> Some (max (int_of_float (ceil (float_of_int prev *. 1.5))) (prev + 10))

let canary_query (title : string) : string =
  let cleaned =
    String.map
      (fun c ->
        if
          (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
          || (c >= '0' && c <= '9') || c = ' ' || c = '-'
        then c
        else ' ')
      title
  in
  let words =
    String.split_on_char ' ' cleaned |> List.map String.trim
    |> List.filter (fun w -> String.length w > 2)
  in
  let rec take n = function
    | [] -> []
    | x :: r -> if n <= 0 then [] else x :: take (n - 1) r
  in
  String.concat " " (take 4 words)

(* ---- the functor ---- *)

module Make (S : Store_sig.S) = struct
  type store = S.t
  type t = { store : S.t; config : Config.t; now_f : unit -> float }

  let make ~store ~config ~now () = { store; config; now_f = now }
  let store t = t.store
  let config t = t.config
  let now t = t.now_f ()
  let with_store t store = { t with store }

  (* ---- search core ---- *)

  let run_query (t : t) (b : Store_sig.base) (gen : int) ~(query : string)
      ~(limit : int) ~(area : string) : (Store_sig.hit list * string, Err.t) result =
    let ladder = Query.ladder query in
    let index_name = bm25_index_name b.id gen in
    let ready =
      match S.bm25_index_ready t.store ~base_id:b.id ~generation:gen ~index_name with
      | Ok r -> r
      | Error _ -> false
    in
    if ready then
      let rec walk = function
        | [] -> Ok ([], "bm25")
        | q :: rest -> (
            match
              S.search_bm25 t.store ~base_id:b.id ~generation:gen ~index_name
                ~query:q ~area ~limit
            with
            | Ok [] -> walk rest
            | Ok hits -> Ok (hits, "bm25")
            | Error { Err.code = Err.Bm25_not_created; _ }
            | Error { Err.code = Err.Bm25_missing; _ } ->
                let q = Option.value (List.nth_opt ladder 0) ~default:query in
                Result.map
                  (fun h -> (h, "lexical"))
                  (S.search_lexical t.store ~base_id:b.id ~generation:gen
                     ~query:q ~area ~limit)
            | Error e -> Error e)
      in
      walk ladder
    else
      let q = Option.value (List.nth_opt ladder 0) ~default:query in
      Result.map
        (fun h -> (h, "lexical"))
        (S.search_lexical t.store ~base_id:b.id ~generation:gen ~query:q ~area
           ~limit)

  (** Echo demotion (K26): for a question-shaped query of >= 4 tokens,
      documents whose body contains the full query string are moved after
      the others. *)
  let demote_echoes (hits : Store_sig.hit list) (query : string) :
      Store_sig.hit list =
    let q = String.lowercase_ascii (String.trim query) in
    let tokens =
      String.split_on_char ' ' q |> List.filter (fun s -> s <> "")
    in
    if List.length tokens < 4 then hits
    else if not (Query.is_question q) then hits
    else
      let echo (h : Store_sig.hit) =
        let c = String.lowercase_ascii h.doc.content in
        let n = String.length q and m = String.length c in
        let rec go i = i + n <= m && (String.sub c i n = q || go (i + 1)) in
        go 0
      in
      let is_e, is_n = List.partition echo hits in
      if is_e <> [] && is_n <> [] then is_n @ is_e else hits

  let hit_json (b : Store_sig.base) (gen : int) ~backend ~query
      (h : Store_sig.hit) : Yojson.Safe.t =
    let d = h.doc in
    let address = address_of_hash d.content_hash in
    let matches = Query.matches ~content:d.content ~query in
    let common =
      [
        ("path", `String d.path);
        ("title", `String d.title);
        ("score", `Float h.score);
        ("matches", `List (List.map (fun s -> `String s) matches));
        ("metadata", d.metadata);
        ("backend", `String backend);
        ("authority", `String "local");
        ("base", `String b.name);
        ("generation", `Int gen);
      ]
    in
    if is_memory b then
      let ref_ = memory_turn_ref b.name d.path in
      `Assoc
        ([
           ("class", `String "memory");
           ("ref", `String ref_);
           ("contentRef", `String (with_content_address ref_ address));
           ("contentAddress", opt_string address);
         ]
        @ (match memory_turn_handle d.path with
          | Some h -> [ ("handle", `String h) ]
          | None -> [])
        @ common)
    else
      let ref_ = page_ref b.name d.path in
      `Assoc
        ([
           ("class", `String "knowledge");
           ("ref", `String ref_);
           ("contentRef", `String (with_content_address ref_ address));
           ("contentAddress", opt_string address);
         ]
        @ common)

  (* ---- base lookup and access ---- *)

  let get_base_checked (t : t) ~(token : Store_sig.token) ~(kb : string) :
      (Store_sig.base, Err.t) result =
    match S.get_base t.store kb with
    | Error _ ->
        Error (Err.make Err.Unknown_base ("knowledge base not found: " ^ kb))
    | Ok b ->
        let* () = check_base_access token b in
        Ok b

  let manifest_json (t : t) (b : Store_sig.base) : Yojson.Safe.t =
    (* Stats describe the documents of the base's active generation. A
       library's documents are pages (area "pages") and it has hypertext
       word counts; a memory base's documents are turns (area "turns") and it
       has no hypertext, so its words are counted from the turn content. *)
    let page_count, word_count =
      match b.active_generation with
      | None -> (0, 0)
      | Some g ->
          if is_memory b then (
            match S.list_docs_under t.store ~base_id:b.id ~generation:g ~area:"turns" ~prefix:"" with
            | Ok docs ->
                let words =
                  List.fold_left
                    (fun acc (d : Store_sig.search_doc) -> acc + Markdown.word_count d.content)
                    0 docs
                in
                (List.length docs, words)
            | Error _ -> (0, 0))
          else (
            let pages =
              match S.page_count t.store ~base_id:b.id ~generation:g with
              | Ok n -> n
              | Error _ -> 0
            in
            let words =
              match S.list_hypertext_docs t.store ~base_id:b.id ~generation:g with
              | Ok docs ->
                  List.fold_left
                    (fun acc (d : Store_sig.hypertext_doc) -> acc + d.word_count)
                    0 docs
              | Error _ -> 0
            in
            (pages, words))
    in
    `Assoc
      [
        ("id", `String b.id);
        ("name", `String b.name);
        ("class", `String (knowledge_class_of b));
        ("authority", `String "local");
        ("base", `String b.name);
        ("boundaryType", `String b.boundary_type);
        ("sourceMode", `String b.source_mode);
        ("sourceStatus", `String b.source_status);
        ("sourceLastRevision", opt_string b.source_last_revision);
        ("sourceConfig", b.source_config);
        ("projectId", opt_string b.project_id);
        ("ownerPrincipal", opt_string b.owner_principal);
        ("indexGeneration", opt_int_j b.active_generation);
        ("generation", opt_int_j b.active_generation);
        ("createdAt", `Float b.created_at);
        ( "stats",
          `Assoc
            [ ("pageCount", `Int page_count); ("wordCount", `Int word_count) ]
        );
        ( "sourceCapabilities",
          `Assoc
            [
              ( "hostedContent",
                `Assoc
                  [
                    ("read", `Bool true);
                    ("write", `Bool false);
                    ("search", `Bool true);
                    ("index", `Bool true);
                    ("ingest", `Bool false);
                  ] );
              ("localRead", `Bool false);
              ("localWrite", `Bool false);
              ("syncAdapter", `String "git_mirror");
            ] );
      ]

  let get_base_json (t : t) ~(token : Store_sig.token) ~(kb : string) :
      (Yojson.Safe.t, Err.t) result =
    let* b = get_base_checked t ~token ~kb in
    Ok (manifest_json t b)

  let get_base (t : t) ~(token : Store_sig.token) ~(kb : string) :
      (Yojson.Safe.t, Err.t) result =
    get_base_json t ~token ~kb

  (* ---- materialization ---- *)

  let file_to_page (f : Git_source.file) : Store_sig.page =
    {
      path = f.path;
      title = title_of f.path f.content;
      content = f.content;
      content_hash = f.content_hash;
      metadata =
        `Assoc
          [ ("sizeBytes", `Int f.size_bytes); ("gitObject", `String f.git_object) ];
    }

  (** Materialize one page into a generation: page doc, OKF concepts/edges,
      phrases, ledger rows. Returns (concepts, edges, candidates). *)
  let materialize_page (t : t) (b : Store_sig.base) (gen : int)
      ~(revision : string) ~(extractor : Extractor.extractor)
      ~(glossary : string list) (f : Git_source.file) :
      ((Store_sig.concept * Store_sig.edge list) list * Store_sig.phrase_candidate list,
      Err.t) result =
    let* () =
      S.upsert_page t.store ~base_id:b.id ~generation:gen (file_to_page f)
    in
    let concepts =
      if Okf.is_concept_path f.path then
        match (Okf.parse ~path:f.path ~content:f.content).concept with
        | Some c ->
            let cs : Store_sig.concept =
              {
                concept_id = c.concept_id;
                path = c.path;
                type_ = c.type_;
                title = c.title;
                description = c.description;
                resource = c.resource;
                tags = c.tags;
                frontmatter = c.frontmatter;
                body = c.body;
                content_hash = f.content_hash;
              }
            in
            let edges =
              List.map
                (fun (e : Okf.edge) : Store_sig.edge ->
                  {
                    source_concept_id = c.concept_id;
                    source_path = c.path;
                    edge_type = Okf.string_of_edge_type e.edge_type;
                    target_concept_id = e.target_concept_id;
                    target_path = e.target_path;
                    target_resource = e.target_resource;
                    label = e.label;
                    metadata = e.metadata;
                  })
                c.edges
            in
            [ (cs, edges) ]
        | None -> []
      else []
    in
    let candidates =
      Extractor.extract_page ~extractor ~glossary ~path:f.path
        ~content_hash:f.content_hash ~content:f.content
    in
    let* () =
      S.replace_phrases t.store ~base_id:b.id ~generation:gen
        ~extractor_version:extractor.version ~path:f.path
        (candidates)
    in
    let now = t.now_f () in
    let* () =
      let rec loop = function
        | [] -> Ok ()
        | r :: rest -> (
            match S.record_ledger t.store r with
            | Ok () -> loop rest
            | Error e -> Error e)
      in
      loop (page_ledger_rows ~b ~revision ~now f)
    in
    Ok (concepts, candidates)

  (** Rebuild derived rows for a whole generation: hypertext, discovery
      snapshot, library root, BM25 index. *)
  let refresh_derived (t : t) (b : Store_sig.base) (gen : int)
      ~(revision : string option) ~(extractor : Extractor.extractor)
      ~(glossary : string list) ~(all_candidates : Store_sig.phrase_candidate list) :
      (string * int * int, Err.t) result =
    let* docs =
      S.list_docs_under t.store ~base_id:b.id ~generation:gen ~area:"pages"
        ~prefix:""
    in
    let docs = List.sort (fun (a : Store_sig.search_doc) (c : Store_sig.search_doc) -> String.compare a.path c.path) docs in
    let page_inputs =
      List.map
        (fun (d : Store_sig.search_doc) ->
          { Hypertext.path = d.path; content = d.content })
        docs
    in
    let hdocs, hlinks, _unresolved =
      Hypertext.build ~knowledge_base:b.name page_inputs
    in
    let hdocs_s =
      List.map
        (fun (d : Hypertext.doc) : Store_sig.hypertext_doc ->
          {
            path = d.path;
            processor_version = Version.hypertext_processor_version;
            title =
              Option.value d.title ~default:(title_of d.path "");
            content_hash = d.content_hash;
            byte_length = d.byte_length;
            word_count = d.word_count;
            heading_count = d.heading_count;
            headings = d.headings;
          })
        hdocs
    in
    let hlinks_s =
      List.map
        (fun (l : Hypertext.link) : Store_sig.link ->
          {
            source_path = l.source_path;
            ordinal = l.ordinal;
            kind = Markdown.string_of_kind l.kind;
            raw = l.raw;
            label = l.label;
            target = Some l.target;
            target_knowledge_base = l.target_knowledge_base;
            target_path = l.target_path;
            target_ref = l.target_ref;
            anchor = l.anchor;
            line = l.line;
            context = Some l.context;
            resolved_exists = l.resolved_exists;
            resolved_anchor_exists = l.resolved_anchor_exists;
          })
        hlinks
    in
    let* () =
      S.replace_hypertext t.store ~base_id:b.id ~generation:gen ~docs:hdocs_s
        ~links:hlinks_s
    in
    let page_count = List.length docs in
    let snap =
      snapshot_of_candidates ~extractor ~page_count ~glossary all_candidates
    in
    let* () = S.put_snapshot t.store ~base_id:b.id ~generation:gen snap in
    let root =
      Content_address.library_root
        (List.map
           (fun (d : Store_sig.search_doc) -> (d.path, "sha256:" ^ d.content_hash))
           docs)
    in
    let* () =
      match revision with
      | Some rev ->
          S.record_ledger t.store
            (ledger_row ~b ~path:"" ~revision:rev ~address:root
               ~unit_:"library" ~anchor:None ~git_object:None ~now:(t.now_f ()))
      | None -> Ok ()
    in
    let* () =
      S.ensure_bm25_index t.store ~base_id:b.id ~generation:gen
        ~index_name:(bm25_index_name b.id gen)
    in
    Ok (root, page_count, List.length hlinks_s)

  let collect_candidates (t : t) (b : Store_sig.base) (gen : int)
      (version : string) : (Store_sig.phrase_candidate list, Err.t) result =
    let* rows =
      S.list_phrases t.store ~base_id:b.id ~generation:gen
        ~extractor_version:version
    in
    Ok (rows)

  (** Sync the active generation of a library base from a snapshot. *)
  let sync_snapshot (t : t) (b : Store_sig.base) (snap : Git_source.snapshot) :
      (Yojson.Safe.t, Err.t) result =
    let* gen =
      match b.active_generation with
      | Some g -> Ok g
      | None ->
          Error
            (Err.make Err.Base_not_ready
               ("base has no active generation: " ^ b.name))
    in
    let extractor = Extractor.rake_v2 in
    let run (s : S.t) =
      let* existing_paths = S.list_paths s ~base_id:b.id ~generation:gen in
      let* existing =
        let rec loop acc = function
          | [] -> Ok acc
          | p :: rest -> (
              match S.get_doc s ~base_id:b.id ~generation:gen ~area:"pages" ~path:p with
              | Ok d -> loop ((p, d.content_hash) :: acc) rest
              | Error { Err.code = Err.Not_found; _ } -> loop acc rest
              | Error e -> Error e)
        in
        loop [] existing_paths
      in
      let present = List.map (fun (f : Git_source.file) -> f.path) snap.files in
      let changed, unchanged =
        List.partition
          (fun (f : Git_source.file) ->
            match List.assoc_opt f.path existing with
            | Some h -> h <> f.content_hash
            | None -> true)
          snap.files
      in
      let deleted =
        if snap.complete then
          List.filter (fun p -> not (List.mem p present)) existing_paths
        else []
      in
      let* () =
        let rec loop = function
          | [] -> Ok ()
          | p :: rest -> (
              match S.delete_path s ~base_id:b.id ~generation:gen ~path:p with
              | Ok () -> loop rest
              | Error e -> Error e)
        in
        loop (List.map (fun (f : Git_source.file) -> f.path) changed @ deleted)
      in
      let pages_content =
        List.map (fun (f : Git_source.file) -> (f.path, f.content)) snap.files
      in
      let glossary = glossary_terms pages_content in
      (* An incremental sync materializes only the changed pages. The concept
         graph is replaced per generation, so keep the concepts/edges of the
         unchanged pages: drop the rows of changed and deleted paths, add the
         freshly materialized ones. *)
      let touched =
        List.map (fun (f : Git_source.file) -> f.path) changed @ deleted
      in
      let* old_concepts = S.list_concepts s ~base_id:b.id ~generation:gen in
      let* old_edges = S.list_edges s ~base_id:b.id ~generation:gen in
      let concepts =
        ref
          (List.filter
             (fun (c : Store_sig.concept) -> not (List.mem c.path touched))
             old_concepts)
      in
      let edges =
        ref
          (List.filter
             (fun (e : Store_sig.edge) -> not (List.mem e.source_path touched))
             old_edges)
      in
      let* () =
        let rec loop = function
          | [] -> Ok ()
          | (f : Git_source.file) :: rest -> (
              match
                materialize_page t b gen ~revision:snap.revision ~extractor
                  ~glossary f
              with
              | Error e -> Error e
              | Ok (cs, _cands) ->
                  List.iter
                    (fun (c, es) ->
                      concepts := c :: !concepts;
                      edges := es @ !edges)
                    cs;
                  loop rest)
        in
        loop changed
      in
      let* () =
        S.replace_concepts s ~base_id:b.id ~generation:gen ~concepts:!concepts
          ~edges:!edges
      in
      let* all_candidates = collect_candidates t b gen extractor.version in
      let* root, pages, links =
        refresh_derived t b gen ~revision:(Some snap.revision) ~extractor
          ~glossary ~all_candidates
      in
      let* () = S.set_source_revision s ~base_id:b.id snap.revision in
      Ok
        (`Assoc
           [
             ("knowledgeBase", `String b.name);
             ("generation", `Int gen);
             ("revisionBefore", opt_string b.source_last_revision);
             ("revisionAfter", `String snap.revision);
             ("changed", `Int (List.length changed));
             ("deleted", `Int (List.length deleted));
             ("unchanged", `Int (List.length unchanged));
             ("complete", `Bool snap.complete);
             ( "skipped",
               `List
                 (List.map
                    (fun (x : Git_source.skipped) -> `String x.path)
                    snap.skipped) );
             ("pages", `Int pages);
             ("links", `Int links);
             ("contentRoot", `String root);
             ( "index",
               `Assoc
                 [ ("status", `String "ready"); ("documentCount", `Int pages) ] );
           ])
    in
    S.with_tx t.store (fun s -> run s)

  let sync_library (t : t) ~(token : Store_sig.token) ~(kb : string)
      ~(force : bool) : (Yojson.Safe.t, Err.t) result =
    let* b = S.get_base t.store kb in
    let* () = check_base_access token b in
    if is_memory b then
      Error (Err.make Err.Read_only "memory bases are not synced from Git")
    else
      let last = Option.value (Hashtbl.find_opt last_fresh b.id) ~default:(-1e12) in
      if (not force) && t.now_f () -. last < fresh_interval_seconds then
        Ok
          (`Assoc
             [
               ("knowledgeBase", `String b.name);
               ("synced", `Bool false);
               ("revision", opt_string b.source_last_revision);
             ])
      else
        match repo_root_of_base b with
        | None ->
            Error (Err.make Err.Unknown_base ("base has no Git source: " ^ b.name))
        | Some root ->
            Hashtbl.replace last_fresh b.id (t.now_f ());
            let ref_ = ref_of_base b in
            let path = path_of_base b in
            let result =
              let* snap = Git_source.snapshot ~root ?ref_ ~path () in
              if
                b.source_last_revision = Some snap.revision
                && b.source_status = "synced"
              then
                let gen = Option.value b.active_generation ~default:1 in
                let* () =
                  S.ensure_bm25_index t.store ~base_id:b.id ~generation:gen
                    ~index_name:(bm25_index_name b.id gen)
                in
                Ok
                  (`Assoc
                     [
                       ("knowledgeBase", `String b.name);
                       ("synced", `Bool false);
                       ("revision", `String snap.revision);
                     ])
              else
                let* res = sync_snapshot t b snap in
                Ok
                  (`Assoc
                     [
                       ("knowledgeBase", `String b.name);
                       ("synced", `Bool true);
                       ("revision", `String snap.revision);
                       ("result", res);
                     ])
            in
            (match result with
            | Ok _ -> ()
            | Error _ -> Hashtbl.remove last_fresh b.id);
            result

  (* ---- rebuild (K11–K15) ---- *)

  let validate_generation (t : t) ~(base : Store_sig.base)
      ~(generation : int) ~(previous : int option) ~(expected_pages : int) :
      (Yojson.Safe.t, Err.t) result =
    let* pages = S.page_count t.store ~base_id:base.id ~generation in
    let reasons = ref [] in
    if pages <> expected_pages then
      reasons :=
        Printf.sprintf "%d pages indexed, expected %d" pages expected_pages
        :: !reasons;
    let* prev_pages =
      match previous with
      | Some pg -> (
          match S.page_count t.store ~base_id:base.id ~generation:pg with
          | Ok n -> Ok n
          | Error _ -> Ok 0)
      | None -> Ok 0
    in
    let canary_gen =
      match previous with Some pg when prev_pages > 0 -> pg | _ -> generation
    in
    let* hdocs =
      S.list_hypertext_docs t.store ~base_id:base.id ~generation:canary_gen
    in
    let* docs =
      S.list_docs_under t.store ~base_id:base.id ~generation:canary_gen
        ~area:"pages" ~prefix:""
    in
    let page_inputs =
      List.map
        (fun (d : Store_sig.search_doc) ->
          { Hypertext.path = d.path; content = d.content })
        docs
    in
    let eps = Hypertext.entrypoints ~knowledge_base:base.name page_inputs in
    let rec take n = function
      | [] -> []
      | x :: r -> if n <= 0 then [] else x :: take (n - 1) r
    in
    let titles =
      List.filter_map
        (fun (e : Hypertext.entrypoint) -> e.title)
        (take 3 eps)
    in
    let _ = hdocs in
    let canaries = ref [] in
    let* () =
      let rec loop = function
        | [] -> Ok ()
        | title :: rest ->
            let q = canary_query title in
            if q = "" then loop rest
            else
              let* hits, _backend =
                run_query t base generation ~query:q ~limit:5 ~area:"pages"
              in
              canaries :=
                `Assoc [ ("query", `String q); ("hits", `Int (List.length hits)) ]
                :: !canaries;
              if hits = [] then
                reasons :=
                  Printf.sprintf "canary \"%s\" found nothing" q :: !reasons;
              loop rest
      in
      loop titles
    in
    let* unresolved_now =
      S.list_unresolved_links t.store ~base_id:base.id ~generation
    in
    let unresolved_now = List.length unresolved_now in
    let* unresolved_before =
      match previous with
      | Some pg when prev_pages > 0 -> (
          match S.list_unresolved_links t.store ~base_id:base.id ~generation:pg with
          | Ok l -> Ok (Some (List.length l))
          | Error _ -> Ok None)
      | _ -> Ok None
    in
    let limit = unresolved_limit unresolved_before in
    (match limit with
    | Some l when unresolved_now > l ->
        reasons :=
          Printf.sprintf "%d unresolved links, limit %d" unresolved_now l
          :: !reasons
    | _ -> ());
    let ok = !reasons = [] in
    Ok
      (`Assoc
         [
           ("ok", `Bool ok);
           ("pages", `Int pages);
           ("expectedPages", `Int expected_pages);
           ("canaries", `List (List.rev !canaries));
           ( "unresolved",
             `Assoc
               [
                 ("previous", opt_int_j unresolved_before);
                 ("current", `Int unresolved_now);
                 ("limit", opt_int_j limit);
               ] );
           ("reasons", `List (List.map (fun s -> `String s) (List.rev !reasons)));
         ])

  let rebuild_generation (t : t) ~(kb : string) ?extractor_version ?reason
      ?(on_progress = fun _ -> ()) () : (Yojson.Safe.t, Err.t) result =
    ignore reason;
    let* b = S.get_base t.store kb in
    if is_memory b then
      Error
        (Err.make Err.Read_only
           "memory bases are rebuilt by memory-sync, not rebuild")
    else
      match repo_root_of_base b with
      | None ->
          Error (Err.make Err.Unknown_base ("base has no Git source: " ^ b.name))
      | Some root ->
          let ref_ = ref_of_base b in
          let path = path_of_base b in
          let* snap = Git_source.snapshot ~root ?ref_ ~path () in
          if not snap.complete then
            Error
              (Err.make (Err.Invalid_argument "snapshot")
                 "refusing to rebuild from an incomplete listing")
          else
            let extractor =
              match extractor_version with
              | Some "rake-v2-memory" -> Extractor.rake_v2_memory
              | Some _ | None -> Extractor.rake_v2
            in
            let* gens = S.list_generations t.store ~base_id:b.id in
            let next =
              1
              + List.fold_left
                  (fun acc (g : Store_sig.generation) -> max acc g.generation)
                  0 gens
            in
            let previous = b.active_generation in
            let now = t.now_f () in
            let total = List.length snap.files in
            let gen_row : Store_sig.generation =
              {
                base_id = b.id;
                generation = next;
                status = Store_sig.Building;
                extractor_version = extractor.version;
                processor_version = Version.hypertext_processor_version;
                config_hash = extractor.config_hash;
                source_revision = Some snap.revision;
                service_version = Version.service_version;
                content_root = None;
                counts =
                  `Assoc
                    [
                      ("stage", `String "start");
                      ("done", `Int 0);
                      ("total", `Int total);
                    ];
                validation = None;
                started_at = Some now;
                completed_at = None;
                activated_at = None;
                retired_at = None;
              }
            in
            let* _ = S.create_generation t.store gen_row in
            let fail msg =
              let* () =
                S.update_generation t.store ~base_id:b.id next
                  ~status:Store_sig.Failed
                  ~counts:(Some (`Assoc [ ("error", `String msg) ])) ~validation:None
                  ~content_root:None ~source_revision:None
              in
              Error (Err.make (Err.Invalid_argument msg) "validation")
            in
            let build () =
              let pages_content =
                List.map
                  (fun (f : Git_source.file) -> (f.path, f.content))
                  snap.files
              in
              let glossary = glossary_terms pages_content in
              let concepts = ref [] and edges = ref [] in
              let done_ = ref 0 in
              let* () =
                let rec loop = function
                  | [] -> Ok ()
                  | (f : Git_source.file) :: rest -> (
                      match
                        materialize_page t b next ~revision:snap.revision
                          ~extractor ~glossary f
                      with
                      | Error e -> Error e
                      | Ok (cs, _cands) ->
                          List.iter
                            (fun (c, es) ->
                              concepts := c :: !concepts;
                              edges := es @ !edges)
                            cs;
                          incr done_;
                          if !done_ mod rebuild_batch_pages = 0 then
                            on_progress
                              (`Assoc
                                 [
                                   ("stage", `String "materialize");
                                   ("done", `Int !done_);
                                   ("total", `Int total);
                                 ]);
                          loop rest)
                in
                loop snap.files
              in
              let* () =
                S.replace_concepts t.store ~base_id:b.id ~generation:next
                  ~concepts:!concepts ~edges:!edges
              in
              let* all_candidates =
                collect_candidates t b next extractor.version
              in
              let* root, pages, links =
                refresh_derived t b next ~revision:(Some snap.revision)
                  ~extractor ~glossary ~all_candidates
              in
              let counts : Yojson.Safe.t option =
                Some
                  (`Assoc
                     [
                       ("pages", `Int pages);
                       ("links", `Int links);
                       ("root", `String root);
                     ])
              in
              let* () =
                S.update_generation t.store ~base_id:b.id next
                  ~status:Store_sig.Validating ~counts ~validation:None
                  ~content_root:(Some root)
                  ~source_revision:(Some snap.revision)
              in
              let* validation =
                validate_generation t ~base:b ~generation:next ~previous
                  ~expected_pages:total
              in
              let ok =
                match Json.bool_opt "ok" validation with
                | Some b -> b
                | None -> false
              in
              let* () =
                S.update_generation t.store ~base_id:b.id next
                  ~status:Store_sig.Validating ~counts
                  ~validation:(Some validation) ~content_root:(Some root)
                  ~source_revision:(Some snap.revision)
              in
              if not ok then
                let reasons =
                  match Json.list_opt "reasons" validation with
                  | Some l ->
                      String.concat "; "
                        (List.filter_map
                           (function `String s -> Some s | _ -> None)
                           l)
                  | None -> "validation failed"
                in
                let* () =
                  S.update_generation t.store ~base_id:b.id next
                    ~status:Store_sig.Failed ~counts
                    ~validation:(Some validation) ~content_root:(Some root)
                    ~source_revision:(Some snap.revision)
                in
                Error
                  (Err.make (Err.Invalid_argument "validation")
                     ("generation failed validation: " ^ reasons))
              else
                match
                  S.swap_generation t.store ~base_id:b.id
                    ~new_generation:next ~expected_active:previous
                    ~expected_revision:b.source_last_revision
                with
                | Ok () ->
                    Ok
                      (`Assoc
                         [
                           ("knowledgeBase", `String b.name);
                           ("status", `String "activated");
                           ("generation", `Int next);
                           ("previousGeneration", opt_int_j previous);
                           ("extractorVersion", `String extractor.version);
                           ("revision", `String snap.revision);
                           ("pages", `Int pages);
                           ("links", `Int links);
                           ("contentRoot", `String root);
                           ("validation", validation);
                         ])
                | Error { Err.code = Err.Conflict; message } ->
                    let* () =
                      S.update_generation t.store ~base_id:b.id next
                        ~status:Store_sig.Failed
                        ~counts:(Some (`Assoc [ ("error", `String ("stale: " ^ message)) ]))
                        ~validation:(Some validation) ~content_root:(Some root)
                        ~source_revision:(Some snap.revision)
                    in
                    Error (Err.make Err.Conflict ("stale: " ^ message))
                | Error e -> Error e
            in
            match build () with
            | Ok j -> Ok j
            | Error e -> (
                match fail e.Err.message with
                | Ok _ | Error _ -> Error e)


  let retire_generations (t : t) ?name () : (Yojson.Safe.t, Err.t) result =
    let* bases = S.list_bases t.store in
    let bases =
      List.filter
        (fun (b : Store_sig.base) ->
          match name with None -> true | Some n -> n = b.name)
        bases
    in
    let now = t.now_f () in
    let dropped = ref [] in
    let* () =
      let rec loop_b = function
        | [] -> Ok ()
        | (b : Store_sig.base) :: rest -> (
            match S.list_generations t.store ~base_id:b.id with
            | Error e -> Error e
            | Ok gens ->
                let rec loop_g = function
                  | [] -> Ok ()
                  | (g : Store_sig.generation) :: gs ->
                      let drop =
                        g.generation <> Option.value b.active_generation ~default:(-1)
                        && (g.status = Store_sig.Failed
                           || (g.status = Store_sig.Retired
                              && match g.retired_at with
                                 | Some r -> now -. r >= retire_grace_seconds
                                 | None -> true))
                      in
                      if drop then
                        match
                          S.drop_generation_rows t.store ~base_id:b.id
                            g.generation ~limit:5000
                        with
                        | Error e -> Error e
                        | Ok rows ->
                            let* () =
                              S.delete_generation t.store ~base_id:b.id
                                g.generation
                            in
                            dropped :=
                              `Assoc
                                [
                                  ("knowledgeBase", `String b.name);
                                  ("generation", `Int g.generation);
                                  ("rows", `Int rows);
                                ]
                              :: !dropped;
                            loop_g gs
                      else loop_g gs
                in
                let* () = loop_g gens in
                loop_b rest)
      in
      loop_b bases
    in
    Ok (`List (List.rev !dropped))

  (* ---- search one ---- *)

  let memory_base_allowed (t : t) ~(token : Store_sig.token)
      (b : Store_sig.base) : (unit, Err.t) result =
    if not (has_cap token Store_sig.Memory) then
      Error
        (Err.make Err.Memory_not_permitted "memory bases need the memory capability")
    else
      match memory_owner_of token with
      | Some owner when b.owner_principal = None || b.owner_principal = Some owner ->
          Ok ()
      | Some owner -> (
          match b.project_id with
          | Some pid -> (
              match S.has_memory_grant t.store ~principal_id:owner ~project_id:pid with
              | Ok true -> Ok ()
              | Ok false | Error _ ->
                  Error
                    (Err.make Err.Memory_not_permitted
                       ("memory base " ^ b.name
                      ^ " is not readable by this token's owner")))
          | None ->
              Error
                (Err.make Err.Memory_not_permitted
                   ("memory base " ^ b.name
                  ^ " is not readable by this token's owner")))
      | None ->
          Error
            (Err.make Err.Memory_not_permitted
               ("memory base " ^ b.name ^ " needs a memory owner"))

  (** Metadata filters for memory turns (project / engine / origin). Each
      is an exact match on the turn's metadata field; a null project means
      the session had no registered project. *)
  type turn_filter = {
    f_project : string option;
    f_engine : string option;
    f_origin : string option;
  }

  let no_turn_filter = { f_project = None; f_engine = None; f_origin = None }

  let filter_hits (flt : turn_filter) (hits : Store_sig.hit list) :
      Store_sig.hit list =
    let matches (h : Store_sig.hit) =
      let m = h.doc.metadata in
      let eq k want =
        match want with
        | None -> true
        | Some w -> (
            match Json.string_opt k m with
            | Some v -> v = w
            | None -> false)
      in
      eq "project" flt.f_project && eq "engine" flt.f_engine
      && eq "origin" flt.f_origin
    in
    List.filter matches hits

  let search_one (t : t) ~(token : Store_sig.token) ~(kb : string)
      ~(query : string) ~(limit : int) ?(filter = no_turn_filter) () :
      (Yojson.Safe.t, Err.t) result =
    let q = String.trim query in
    if q = "" then Error (Err.make (Err.Invalid_argument "query") "Search query is required")
    else
      let* b = get_base_checked t ~token ~kb in
      let* () = if is_memory b then memory_base_allowed t ~token b else Ok () in
      let* gen =
        match b.active_generation with
        | Some g -> Ok g
        | None -> Error (Err.make Err.Base_not_ready ("base is not ready: " ^ b.name))
      in
      let lim = opt_int (Some limit) ~default:search_default ~min:1 ~max:search_max in
      let area = area_of b in
      let* hits, backend =
        run_query t b gen ~query:(Query.strip_filler q) ~limit:lim ~area
      in
      let hits = demote_echoes hits q in
      let hits = if is_memory b then filter_hits filter hits else hits in
      let results = List.map (hit_json b gen ~backend ~query:q) hits in
      Ok
        (`Assoc
           [
             ("query", `String q);
             ("total", `Int (List.length results));
             ("backend", `String backend);
             ("results", `List results);
           ])

  (* ---- search all (K2, K27) ---- *)

  let memory_wanted ~(boundary_type : string option) ~(source_mode : string option) =
    (boundary_type = Some "personal" || source_mode = Some "session")
    && boundary_type <> Some "shared"
    && source_mode <> Some "git"

  let library_wanted ~(boundary_type : string option) ~(source_mode : string option) =
    (boundary_type = None || boundary_type = Some "shared")
    && (source_mode = None || source_mode = Some "git")

  let partial_failure (name : string) (message : string) : Yojson.Safe.t =
    `Assoc
      [
        ("knowledgeBase", `Assoc [ ("name", `String name) ]);
        ("message", `String message);
      ]

  let search_all (t : t) ~(token : Store_sig.token) ~(query : string)
      ~(limit : int) ~(per_kb_limit : int) ~(boundary_type : string option)
      ~(source_mode : string option) ?(filter = no_turn_filter) () :
      (Yojson.Safe.t, Err.t) result =
    let q = String.trim query in
    if q = "" then Error (Err.make (Err.Invalid_argument "query") "Search query is required")
    else
      let mem_wanted = memory_wanted ~boundary_type ~source_mode in
      let lib_wanted = library_wanted ~boundary_type ~source_mode in
      let limit = clamp limit ~min:1 ~max:search_max in
      let per_kb_limit = clamp per_kb_limit ~min:1 ~max:per_kb_max in
      let* bases = S.list_bases t.store in
      let groups = ref [] and partial = ref [] and searched = ref 0 in
      let add_group (b : Store_sig.base) (gen : int) (backend : string)
          (hits : Store_sig.hit list) =
        let results = List.map (hit_json b gen ~backend ~query:q) hits in
        groups :=
          `Assoc
            [
              ("knowledgeBase", manifest_json t b);
              ("results", `List results);
            ]
          :: !groups
      in
      List.iter
        (fun (b : Store_sig.base) ->
          if b.removed_at <> None then ()
          else if is_memory b then
            if not mem_wanted then ()
            else if not (has_cap token Store_sig.Memory) then
              partial := partial_failure b.name "memory capability required" :: !partial
            else if not (has_cap token Store_sig.Read) then
              partial := partial_failure b.name "read capability required" :: !partial
            else (
              match memory_base_allowed t ~token b with
              | Error e -> partial := partial_failure b.name e.Err.message :: !partial
              | Ok () -> (
                  match b.active_generation with
                  | None ->
                      partial :=
                        partial_failure b.name "base is not ready" :: !partial
                  | Some gen -> (
                      match
                        run_query t b gen ~query:(Query.strip_filler q)
                          ~limit:per_kb_limit ~area:(area_of b)
                      with
                      | Error e ->
                          partial := partial_failure b.name e.Err.message :: !partial
                      | Ok (hits, backend) ->
                          incr searched;
                          let hits = demote_echoes hits q in
                          let hits = filter_hits filter hits in
                          if hits <> [] then add_group b gen backend hits)))
          else if not lib_wanted then ()
          else if not (has_cap token Store_sig.Read) then
            partial := partial_failure b.name "read capability required" :: !partial
          else if not (match b.project_id with Some pid -> Token.in_scope token ~project_id:pid | None -> true) then
            partial := partial_failure b.name "project is outside this token's scope" :: !partial
          else (
            match b.active_generation with
            | None ->
                partial := partial_failure b.name "base is not ready" :: !partial
            | Some gen -> (
                match
                  run_query t b gen ~query:(Query.strip_filler q)
                    ~limit:per_kb_limit ~area:(area_of b)
                with
                | Error e ->
                    partial := partial_failure b.name e.Err.message :: !partial
                | Ok (hits, backend) ->
                    incr searched;
                    let hits = demote_echoes hits q in
                    if hits <> [] then add_group b gen backend hits)))
        bases;
      let groups = List.rev !groups in
      (* Round-robin by per-base rank until [limit]. *)
      let extract_results g =
        match g with
        | `Assoc l -> (
            match List.assoc_opt "results" l with
            | Some (`List r) -> r
            | _ -> [])
        | _ -> []
      in
      let lists = List.map (fun g -> Array.of_list (extract_results g)) groups in
      let counts = Array.of_list (List.map Array.length lists) in
      let selected = List.map (fun _ -> []) groups |> Array.of_list in
      let taken = ref 0 in
      let rank = ref 0 in
      let advanced = ref true in
      let arr = Array.of_list lists in
      while !advanced && !taken < limit do
        advanced := false;
        Array.iteri
          (fun gi a ->
            if !taken < limit && !rank < counts.(gi) then (
              selected.(gi) <- a.(!rank) :: selected.(gi);
              incr taken;
              advanced := true))
          arr;
        incr rank
      done;
      let out_groups =
        List.mapi
          (fun gi g ->
            if selected.(gi) = [] then None
            else
              match g with
              | `Assoc l ->
                  Some
                    (`Assoc
                       (List.remove_assoc "results" l
                       @ [ ("results", `List (List.rev selected.(gi))) ]))
              | _ -> Some g)
          groups
        |> List.filter_map (fun x -> x)
      in
      let total =
        List.fold_left
          (fun acc g -> acc + List.length (extract_results g))
          0 out_groups
      in
      Ok
        (`Assoc
           [
             ("query", `String q);
             ("searched", `Int !searched);
             ("total", `Int total);
             ("groups", `List out_groups);
             ("partialFailures", `List (List.rev !partial));
           ])

  (* ---- reads ---- *)

  let page_row (t : t) (b : Store_sig.base) (path : string) :
      (Store_sig.search_doc, Err.t) result =
    match b.active_generation with
    | None -> Error (Err.make Err.Base_not_ready ("base is not ready: " ^ b.name))
    | Some gen -> (
        match
          S.get_doc t.store ~base_id:b.id ~generation:gen ~area:(area_of b) ~path
        with
        | Ok d -> Ok d
        | Error { Err.code = Err.Not_found; _ } ->
            Error (Err.make Err.Not_found ("page not found: " ^ path))
        | Error e -> Error e)

  let read_page (t : t) ~(token : Store_sig.token) ~(kb : string)
      ~(path : string) ~(max_bytes : int option) : (Yojson.Safe.t, Err.t) result =
    let* b = get_base_checked t ~token ~kb in
    let* path = Ref_parse.normalize_path path in
    let* () = if is_memory b then memory_base_allowed t ~token b else Ok () in
    let* d = page_row t b path in
    let address = address_of_hash d.content_hash in
    let gen = Option.value b.active_generation ~default:0 in
    if is_memory b then
      let ref_ = memory_turn_ref b.name d.path in
      let content, truncated, n = bounded_content ~marker:true d.content max_bytes in
      Ok
        (`Assoc
           ([
              ("class", `String "memory");
              ("base", `String b.name);
              ("generation", `Int gen);
              ("path", `String d.path);
              ("ref", `String ref_);
              ("contentRef", `String (with_content_address ref_ address));
              ("contentAddress", opt_string address);
              ("title", `String d.title);
              ("content", `String content);
              ("metadata", d.metadata);
            ]
           @
           if truncated then [ ("truncated", `Bool true); ("byteLength", `Int n) ]
           else []))
    else
      let ref_ = page_ref b.name d.path in
      let content, truncated, n = bounded_content d.content max_bytes in
      Ok
        (`Assoc
           ([
              ("class", `String "knowledge");
              ("base", `String b.name);
              ("generation", `Int gen);
              ("path", `String d.path);
              ("ref", `String ref_);
              ("contentRef", `String (with_content_address ref_ address));
              ("contentAddress", opt_string address);
              ("title", `String d.title);
              ("content", `String content);
              ("metadata", d.metadata);
            ]
           @
           if truncated then [ ("truncated", `Bool true); ("byteLength", `Int n) ]
           else []))

  let headings_json (content : string) : Yojson.Safe.t =
    (* Strip OKF frontmatter: its closing --- would otherwise make the last
       YAML line a setext heading (and an anchor nobody can reach). *)
    let body =
      match Okf.split_frontmatter content with Some (_, b) -> b | None -> content
    in
    `List
      (List.map
         (fun (h : Markdown.heading) ->
           `Assoc
             [
               ("level", `Int h.level);
               ("text", `String h.text);
               ("anchor", `String h.anchor);
             ])
         (Markdown.headings body))

  let read_knowledge_ref (t : t) ~(token : Store_sig.token) ~(kb : string)
      ~(path : string) ~(anchor : string option) ~(pinned : string option)
      ~(max_bytes : int option) : (Yojson.Safe.t, Err.t) result =
    let* b = get_base_checked t ~token ~kb in
    if is_memory b then
      Error
        (Err.make Err.Bad_ref
           "a memory base is read by a memory turn reference, not a page path")
    else
      let* d = page_row t b path in
      let page_address = address_of_hash d.content_hash in
      let section_address =
        match anchor with
        | Some a -> Content_address.section_address d.content a
        | None -> None
      in
      let cited = match anchor with Some _ -> section_address | None -> page_address in
      let doc_ref = page_ref_anchor b.name d.path anchor in
      let* () =
        match pinned with
        | None -> Ok ()
        | Some p ->
            if cited = Some p then Ok ()
            else
              Error
                (Err.make (Err.Superseded doc_ref)
                   (Content_address.superseded_message doc_ref p cited))
      in
      let content, truncated, n = bounded_content d.content max_bytes in
      let gen = Option.value b.active_generation ~default:0 in
      let anchor_fields =
        match anchor with
        | Some a ->
            let sc =
              match Content_address.section_content d.content a with
              | Some s -> `String s
              | None -> `Null
            in
            [ ("sectionAddress", opt_string section_address); ("sectionContent", sc) ]
        | None -> []
      in
      let trunc_fields =
        if truncated then [ ("truncated", `Bool true); ("byteLength", `Int n) ] else []
      in
      Ok
        (`Assoc
           ([
              ("class", `String "knowledge");
              ("base", `String b.name);
              ("generation", `Int gen);
              ("path", `String d.path);
              ("ref", `String doc_ref);
              ("anchor", opt_string anchor);
              ("contentAddress", opt_string page_address);
              ("contentRef", `String (with_content_address doc_ref cited));
              ("title", `String d.title);
              ("content", `String content);
              ("headings", headings_json d.content);
            ]
           @ anchor_fields @ trunc_fields))

  let read_memory_turn (t : t) ~(token : Store_sig.token) ~(kb : string)
      ~(path : string) ~(pinned : string option) ~(max_bytes : int option) :
      (Yojson.Safe.t, Err.t) result =
    let* b = get_base_checked t ~token ~kb in
    if not (is_memory b) then
      Error (Err.make Err.Bad_ref "a memory turn reference names a memory base")
    else
      let* () = memory_base_allowed t ~token b in
      let* d = page_row t b path in
      let address = address_of_hash d.content_hash in
      let ref_ = memory_turn_ref b.name d.path in
      let* () =
        match pinned with
        | None -> Ok ()
        | Some p ->
            if address = Some p then Ok ()
            else
              Error
                (Err.make (Err.Superseded ref_)
                   (Content_address.superseded_message ref_ p address))
      in
      let content, truncated, n = bounded_content ~marker:true d.content max_bytes in
      let thread_id, turn =
        match String.split_on_char '/' d.path with
        | [ "threads"; tid; _ ] -> (tid, turn_number d.path)
        | _ -> ("", None)
      in
      let gen = Option.value b.active_generation ~default:0 in
      let neighbour n =
        let p = Printf.sprintf "threads/%s/turn-%d" thread_id n in
        match
          S.get_doc t.store ~base_id:b.id ~generation:gen ~area:"turns" ~path:p
        with
        | Ok nd ->
            `Assoc
              [
                ("path", `String nd.path);
                ("ref", `String (memory_turn_ref b.name nd.path));
                ("title", `String nd.title);
              ]
        | Error _ -> `Null
      in
      let handle =
        match turn with
        | Some n -> Printf.sprintf "thread:%s#turn-%d" thread_id n
        | None -> ""
      in
      Ok
        (`Assoc
           ([
              ("class", `String "memory");
              ("base", `String b.name);
              ("generation", `Int gen);
              ("path", `String d.path);
              ("ref", `String ref_);
              ("handle", `String handle);
              ("contentAddress", opt_string address);
              ("contentRef", `String (with_content_address ref_ address));
              ("title", `String d.title);
              ("content", `String content);
              ("metadata", d.metadata);
              ( "previous",
                match turn with Some n when n > 1 -> neighbour (n - 1) | _ -> `Null
              );
              ("next", (match turn with Some n -> neighbour (n + 1) | None -> `Null));
            ]
           @
           if truncated then [ ("truncated", `Bool true); ("byteLength", `Int n) ]
           else []))

  let find_thread (t : t) ~(token : Store_sig.token) ~(thread_id : string) :
      (Yojson.Safe.t, Err.t) result =
    if not (has_cap token Store_sig.Memory) then
      Error (Err.make Err.Memory_not_permitted "memory bases need the memory capability")
    else
      let* bases = S.list_bases t.store in
      let mem_bases =
        List.filter
          (fun (b : Store_sig.base) -> is_memory b && b.removed_at = None)
          bases
      in
      let prefix = Printf.sprintf "threads/%s/" thread_id in
      let rec search = function
        | [] ->
            Error
              (Err.make Err.Not_found
                 (Printf.sprintf "thread \"%s\" is not in any memory base"
                    thread_id))
        | (b : Store_sig.base) :: rest -> (
            match memory_base_allowed t ~token b with
            | Error _ -> search rest
            | Ok () -> (
                match b.active_generation with
                | None -> search rest
                | Some gen -> (
                    match
                      S.list_docs_under t.store ~base_id:b.id ~generation:gen
                        ~area:"turns" ~prefix
                    with
                    | Error _ | Ok [] -> search rest
                    | Ok docs ->
                        let turns =
                          List.sort
                            (fun (a : Store_sig.search_doc)
                                 (c : Store_sig.search_doc) ->
                              compare
                                (Option.value (turn_number a.path) ~default:0)
                                (Option.value (turn_number c.path) ~default:0))
                            docs
                        in
                        Ok
                          (`Assoc
                             [
                               ("memoryBase", `String b.name);
                               ("threadId", `String thread_id);
                               ( "turns",
                                 `List
                                   (List.map
                                      (fun (d : Store_sig.search_doc) ->
                                        `Assoc
                                          [
                                            ("path", `String d.path);
                                            ("title", `String d.title);
                                            ( "ref",
                                              `String (memory_turn_ref b.name d.path)
                                            );
                                          ])
                                      turns) );
                             ]))))
      in
      search mem_bases

  let read_ref (t : t) ~(token : Store_sig.token) ~(ref_ : string)
      ~(max_bytes : int option) : (Yojson.Safe.t, Err.t) result =
    let* parsed = Ref_parse.parse ref_ in
    match parsed with
    | Ref_parse.Ref k ->
        read_knowledge_ref t ~token ~kb:k.knowledge_base ~path:k.path
          ~anchor:k.anchor ~pinned:k.content ~max_bytes
    | Ref_parse.Memory_turn m ->
        read_memory_turn t ~token ~kb:m.base
          ~path:(Printf.sprintf "threads/%s/turn-%d" m.thread_id m.turn)
          ~pinned:m.content ~max_bytes
    | Ref_parse.Thread th -> (
        match th.turn with
        | None -> find_thread t ~token ~thread_id:th.thread_id
        | Some n -> (
            let* bases = S.list_bases t.store in
            let mem =
              List.filter
                (fun (b : Store_sig.base) -> is_memory b && b.removed_at = None)
                bases
            in
            match mem with
            | [] -> Error (Err.make Err.Unknown_base "no memory base")
            | b :: _ ->
                read_memory_turn t ~token ~kb:b.name
                  ~path:(Printf.sprintf "threads/%s/turn-%d" th.thread_id n)
                  ~pinned:th.content ~max_bytes))
    | Ref_parse.Handle _ | Ref_parse.Requirement _ ->
        Error (Err.make Err.Bad_ref "not a knowledge or memory reference")

  (* ---- pages list ---- *)

  let pages_list (t : t) ~(token : Store_sig.token) ~(kb : string)
      ~(path : string option) ~(limit : int option) ~(offset : int option) :
      (Yojson.Safe.t, Err.t) result =
    let* b = get_base_checked t ~token ~kb in
    let* () = if is_memory b then memory_base_allowed t ~token b else Ok () in
    let* gen =
      match b.active_generation with
      | Some g -> Ok g
      | None -> Error (Err.make Err.Base_not_ready ("base is not ready: " ^ b.name))
    in
    let* dir =
      match path with None -> Ok "" | Some p -> Ref_parse.normalize_path p
    in
    let* docs =
      S.list_docs_under t.store ~base_id:b.id ~generation:gen ~area:(area_of b)
        ~prefix:dir
    in
    let entries = Hashtbl.create 16 in
    List.iter
      (fun (d : Store_sig.search_doc) ->
        let p = d.path in
        let under =
          dir = ""
          || (String.length p > String.length dir
             && String.sub p 0 (String.length dir + 1) = dir ^ "/")
        in
        if under then
          let rest =
            if dir = "" then p
            else String.sub p (String.length dir + 1) (String.length p - String.length dir - 1)
          in
          match String.index_opt rest '/' with
          | Some i ->
              let child = String.sub rest 0 i in
              let child_path = if dir = "" then child else dir ^ "/" ^ child in
              Hashtbl.replace entries child_path ("directory", child, child_path)
          | None -> Hashtbl.replace entries p ("file", rest, p))
      docs;
    let list =
      Hashtbl.fold (fun _ v acc -> v :: acc) entries []
      |> List.sort (fun (t1, n1, p1) (t2, n2, p2) ->
             let c =
               compare
                 (if t1 = "directory" then 0 else 1)
                 (if t2 = "directory" then 0 else 1)
             in
             if c <> 0 then c
             else
               let c = String.compare n1 n2 in
               if c <> 0 then c else String.compare p1 p2)
    in
    let total = List.length list in
    let lim = opt_int limit ~default:pages_default ~min:1 ~max:pages_max in
    let off = max 0 (Option.value offset ~default:0) in
    let page = list |> List.filteri (fun i _ -> i >= off && i < off + lim) in
    Ok
      (`Assoc
         [
           ( "pages",
             `List
               (List.map
                  (fun (ty, name, path) ->
                    `Assoc
                      [
                        ("name", `String name);
                        ("type", `String ty);
                        ("path", `String path);
                      ])
                  page) );
           ("total", `Int total);
           ("limit", `Int lim);
           ("offset", `Int off);
         ])

  (* ---- links / backlinks / hypertext / entrypoints / unresolved / graph ---- *)

  let link_json (l : Store_sig.link) : Yojson.Safe.t =
    `Assoc
      [
        ("kind", `String l.kind);
        ("raw", `String l.raw);
        ("label", opt_string l.label);
        ("target", opt_string l.target);
        ("targetKnowledgeBase", opt_string l.target_knowledge_base);
        ("targetPath", opt_string l.target_path);
        ("targetRef", opt_string l.target_ref);
        ("anchor", opt_string l.anchor);
        ("line", `Int l.line);
        ("context", opt_string l.context);
        ( "resolvedTarget",
          `Assoc
            [
              ("exists", `Bool l.resolved_exists);
              ("anchorExists", `Bool l.resolved_anchor_exists);
            ] );
      ]

  let links (t : t) ~(token : Store_sig.token) ~(kb : string) ~(path : string)
      ~(resolve : bool) : (Yojson.Safe.t, Err.t) result =
    let* b = get_base_checked t ~token ~kb in
    if is_memory b then
      Error (Err.make Err.Read_only "memory turns have no hypertext or links")
    else
      let* path = Ref_parse.normalize_path path in
      let* _ = page_row t b path in
      let gen = Option.value b.active_generation ~default:0 in
      let* ls = S.list_links_from t.store ~base_id:b.id ~generation:gen ~path in
      let ls =
        List.sort
          (fun (a : Store_sig.link) (c : Store_sig.link) ->
            compare a.ordinal c.ordinal)
          ls
      in
      let json =
        List.map
          (fun (l : Store_sig.link) ->
            let kind =
              match l.kind with
              | "external" | "file_resource" -> "external"
              | _ -> "internal_page"
            in
            let base =
              [
                ("kind", `String kind);
                ("raw", `String l.raw);
                ("label", opt_string l.label);
                ("target", opt_string l.target);
                ("targetRef", opt_string l.target_ref);
                ("anchor", opt_string l.anchor);
                ("line", `Int l.line);
                ("context", opt_string l.context);
              ]
            in
            let fields =
              if resolve && kind = "internal_page" then
                base
                @ [
                    ( "resolvedTarget",
                      `Assoc
                        [
                          ("path", opt_string l.target_path);
                          ("ref", opt_string l.target_ref);
                          ("exists", `Bool l.resolved_exists);
                          ("readable", `Bool true);
                        ] );
                  ]
              else base
            in
            `Assoc fields)
          ls
      in
      Ok
        (`Assoc
           [
             ( "source",
               `Assoc
                 [
                   ("knowledgeBase", `String b.name);
                   ("path", `String path);
                   ("ref", `String (page_ref b.name path));
                 ] );
             ("links", `List json);
           ])

  let backlinks_json (t : t) (b : Store_sig.base) (gen : int) (page : string)
      (limit : int) : (Yojson.Safe.t list, Err.t) result =
    let* ls =
      S.list_links_to t.store ~base_id:b.id ~generation:gen ~target_path:page
    in
    let* docs = S.list_hypertext_docs t.store ~base_id:b.id ~generation:gen in
    let titles = Hashtbl.create 16 in
    List.iter
      (fun (d : Store_sig.hypertext_doc) -> Hashtbl.replace titles d.path d.title)
      docs;
    let ls =
      List.filter (fun (l : Store_sig.link) -> l.resolved_exists) ls
      |> List.sort (fun (a : Store_sig.link) (c : Store_sig.link) ->
             let r = String.compare a.source_path c.source_path in
             if r <> 0 then r else compare a.ordinal c.ordinal)
      |> List.filteri (fun i _ -> i < limit)
    in
    Ok
      (List.map
         (fun (l : Store_sig.link) ->
           `Assoc
             [
               ("source", `String l.source_path);
               ( "sourceTitle",
                 `String
                   (Option.value (Hashtbl.find_opt titles l.source_path)
                      ~default:"") );
               ("kind", `String l.kind);
               ("raw", `String l.raw);
               ("label", opt_string l.label);
               ("target", opt_string l.target);
               ("targetPath", opt_string l.target_path);
               ("targetRef", opt_string l.target_ref);
               ("anchor", opt_string l.anchor);
               ("line", `Int l.line);
               ("context", opt_string l.context);
             ])
         ls)

  let memory_backlinks (t : t) ~(token : Store_sig.token) ~(kb : string)
      ~(path : string) ~(limit : int option) : (Yojson.Safe.t, Err.t) result =
    if not (has_cap token Store_sig.Memory) then
      Error
        (Err.make Err.Memory_not_permitted
           "memory backlinks need the memory capability")
    else
      let lim = opt_int limit ~default:20 ~min:1 ~max:100 in
      let* bases = S.list_bases t.store in
      let mem_bases =
        List.filter
          (fun (b : Store_sig.base) -> is_memory b && b.removed_at = None)
          bases
      in
      let out = ref [] in
      let* () =
        let rec loop = function
          | [] -> Ok ()
          | (b : Store_sig.base) :: rest -> (
              match memory_base_allowed t ~token b with
              | Error _ -> loop rest
              | Ok () -> (
                  match b.active_generation with
                  | None -> loop rest
                  | Some gen -> (
                      match
                        S.list_links_to t.store ~base_id:b.id ~generation:gen
                          ~target_path:path
                      with
                      | Error _ -> loop rest
                      | Ok ls ->
                          List.iter
                            (fun (l : Store_sig.link) ->
                              if l.target_knowledge_base = Some kb then
                                match l.source_path with
                                | sp
                                  when String.length sp > 8
                                       && String.sub sp 0 8 = "threads/" ->
                                    out :=
                                      `Assoc
                                        [
                                          ("class", `String "memory");
                                          ("memoryBase", `String b.name);
                                          ("path", `String sp);
                                          ( "ref",
                                            `String (memory_turn_ref b.name sp) );
                                          ( "handle",
                                            opt_string (memory_turn_handle sp) );
                                          ("mention", `String l.raw);
                                        ]
                                      :: !out
                                | _ -> ())
                            ls;
                          loop rest)))
        in
        loop mem_bases
      in
      Ok
        (`List (List.filteri (fun i _ -> i < lim) (List.rev !out)))

  let backlinks (t : t) ~(token : Store_sig.token) ~(kb : string)
      ~(path : string) ~(limit : int option) : (Yojson.Safe.t, Err.t) result =
    let* b = get_base_checked t ~token ~kb in
    if is_memory b then
      Error (Err.make Err.Read_only "memory turns have no backlinks")
    else
      let* path = Ref_parse.normalize_path path in
      let gen = Option.value b.active_generation ~default:0 in
      let* bl = backlinks_json t b gen path (Option.value limit ~default:20) in
      let fields =
        [
          ( "source",
            `Assoc
              [
                ("knowledgeBase", `String b.name);
                ("path", `String path);
                ("ref", `String (page_ref b.name path));
              ] );
          ("backlinks", `List bl);
        ]
      in
      if has_cap token Store_sig.Memory then
        let* mb = memory_backlinks t ~token ~kb ~path ~limit in
        Ok (`Assoc (fields @ [ ("memoryBacklinks", mb) ]))
      else Ok (`Assoc fields)

  let hypertext (t : t) ~(token : Store_sig.token) ~(kb : string)
      ~(path : string) : (Yojson.Safe.t, Err.t) result =
    let* b = get_base_checked t ~token ~kb in
    if is_memory b then
      Error (Err.make Err.Read_only "memory turns have no hypertext")
    else
      let* path = Ref_parse.normalize_path path in
      let gen = Option.value b.active_generation ~default:0 in
      let* docs = S.list_hypertext_docs t.store ~base_id:b.id ~generation:gen in
      match List.find_opt (fun (d : Store_sig.hypertext_doc) -> d.path = path) docs with
      | None -> Error (Err.make Err.Not_found "Hypertext metadata not found")
      | Some d ->
          let* ls = S.list_links_from t.store ~base_id:b.id ~generation:gen ~path in
          let ls =
            List.sort
              (fun (a : Store_sig.link) (c : Store_sig.link) ->
                compare a.ordinal c.ordinal)
              ls
          in
          let* bl = backlinks_json t b gen path 20 in
          Ok
            (`Assoc
               [
                 ( "source",
                   `Assoc
                     [
                       ("knowledgeBase", `String b.name);
                       ("path", `String path);
                       ("ref", `String (page_ref b.name path));
                     ] );
                 ( "document",
                   `Assoc
                     [
                       ("path", `String d.path);
                       ("title", `String d.title);
                       ("contentHash", `String d.content_hash);
                       ("byteLength", `Int d.byte_length);
                       ("wordCount", `Int d.word_count);
                       ("headingCount", `Int d.heading_count);
                       ("headings", d.headings);
                     ] );
                 ("links", `List (List.map link_json ls));
                 ("backlinks", `List bl);
               ])

  let entrypoints (t : t) ~(token : Store_sig.token) ~(kb : string)
      ~(limit : int option) : (Yojson.Safe.t, Err.t) result =
    let* b = get_base_checked t ~token ~kb in
    let lim = opt_int limit ~default:entrypoints_default ~min:1 ~max:entrypoints_max in
    let gen = Option.value b.active_generation ~default:0 in
    let* docs =
      S.list_docs_under t.store ~base_id:b.id ~generation:gen ~area:(area_of b)
        ~prefix:""
    in
    let inputs =
      List.map
        (fun (d : Store_sig.search_doc) ->
          { Hypertext.path = d.path; content = d.content })
        docs
    in
    let eps = Hypertext.entrypoints ~knowledge_base:b.name inputs in
    let eps = List.filteri (fun i _ -> i < lim) eps in
    Ok
      (`Assoc
         [
           ("knowledgeBase", manifest_json t b);
           ( "entrypoints",
             `List
               (List.map
                  (fun (e : Hypertext.entrypoint) ->
                    `Assoc
                      [
                        ("path", `String e.path);
                        ("title", opt_string e.title);
                        ("ref", `String (page_ref b.name e.path));
                        ("score", `Float e.score);
                        ("inboundLinks", `Int e.inbound_links);
                        ("outboundLinks", `Int e.outbound_links);
                        ("headingCount", `Int e.heading_count);
                        ( "unresolvedOutboundLinks",
                          `Int e.unresolved_outbound_links );
                      ])
                  eps) );
         ])

  let unresolved (t : t) ~(token : Store_sig.token) ~(kb : string)
      ~(limit : int option) : (Yojson.Safe.t, Err.t) result =
    let* b = get_base_checked t ~token ~kb in
    let lim = opt_int limit ~default:unresolved_default ~min:1 ~max:unresolved_max in
    let gen = Option.value b.active_generation ~default:0 in
    let* ls = S.list_unresolved_links t.store ~base_id:b.id ~generation:gen in
    let ls = List.filteri (fun i _ -> i < lim) ls in
    Ok
      (`Assoc
         [
           ("knowledgeBase", manifest_json t b);
           ( "links",
             `List
               (List.map
                  (fun (l : Store_sig.link) ->
                    `Assoc
                      [
                        ("source", `String l.source_path);
                        ("link", link_json l);
                      ])
                  ls) );
         ])

  let graph (t : t) ~(token : Store_sig.token) ~(kb : string)
      ~(type_ : string option) : (Yojson.Safe.t, Err.t) result =
    let* b = get_base_checked t ~token ~kb in
    let gen = Option.value b.active_generation ~default:0 in
    let* concepts = S.list_concepts t.store ~base_id:b.id ~generation:gen in
    let concepts =
      match type_ with
      | None -> concepts
      | Some ty ->
          List.filter (fun (c : Store_sig.concept) -> c.type_ = ty) concepts
    in
    let concepts = List.filteri (fun i _ -> i < graph_max_concepts) concepts in
    let* edges = S.list_edges t.store ~base_id:b.id ~generation:gen in
    let edges = List.filteri (fun i _ -> i < graph_max_edges) edges in
    Ok
      (`Assoc
         [
           ("knowledgeBase", manifest_json t b);
           ( "concepts",
             `List
               (List.map
                  (fun (c : Store_sig.concept) ->
                    `Assoc
                      [
                        ("conceptId", `String c.concept_id);
                        ("path", `String c.path);
                        ("ref", `String (page_ref b.name c.path));
                        ("type", `String c.type_);
                        ("title", `String c.title);
                        ("description", opt_string c.description);
                        ("tags", `List (List.map (fun s -> `String s) c.tags));
                      ])
                  concepts) );
           ( "edges",
             `List
               (List.map
                  (fun (e : Store_sig.edge) ->
                    `Assoc
                      [
                        ("sourceConceptId", `String e.source_concept_id);
                        ("sourcePath", `String e.source_path);
                        ("edgeType", `String e.edge_type);
                        ("targetConceptId", opt_string e.target_concept_id);
                        ("targetPath", opt_string e.target_path);
                        ("targetResource", opt_string e.target_resource);
                        ("label", opt_string e.label);
                        ("metadata", e.metadata);
                      ])
                  edges) );
           ( "truncated",
             `Bool
               (List.length concepts >= graph_max_concepts
              || List.length edges >= graph_max_edges) );
         ])

  let discovery (t : t) ~(token : Store_sig.token) ~(kb : string)
      ~(refresh : bool) ~(reindex : bool) : (Yojson.Safe.t, Err.t) result =
    let* b = get_base_checked t ~token ~kb in
    let* () =
      if refresh || reindex then
        if has_cap token Store_sig.Admin then Ok ()
        else
          Error
            (Err.make (Err.Capability_required "admin")
               "discovery refresh needs the admin capability")
      else Ok ()
    in
    let gen = Option.value b.active_generation ~default:0 in
    let* snap = S.get_snapshot t.store ~base_id:b.id ~generation:gen in
    let* snap =
      match snap with
      | Some s when s.status = "ready" && not refresh -> Ok (Some s)
      | _ ->
          if refresh then
            let extractor = Extractor.rake_v2 in
            let* cands = collect_candidates t b gen extractor.version in
            let* docs =
              S.list_docs_under t.store ~base_id:b.id ~generation:gen
                ~area:"pages" ~prefix:""
            in
            let s =
              snapshot_of_candidates ~extractor ~page_count:(List.length docs)
                ~glossary:[] cands
            in
            let* () = S.put_snapshot t.store ~base_id:b.id ~generation:gen s in
            Ok (Some s)
          else Ok snap
    in
    match snap with
    | None -> Error (Err.make Err.Not_found "Discovery snapshot not found")
    | Some s ->
        Ok
          (`Assoc
             [
               ("knowledgeBase", manifest_json t b);
               ("status", `String s.status);
               ("extractorVersion", `String s.extractor_version);
               ("configHash", `String s.config_hash);
               ("generation", `Int gen);
               ("contentRevision", opt_string s.content_revision);
               ("generatedAt", opt_float None);
               ("updatedAt", opt_float None);
               ("metadata", `Assoc []);
               ( "discovery",
                 `Assoc
                   ( [
                       ("catalog", s.catalog);
                       ("topConcepts", s.top_concepts);
                       ("conceptMap", s.concept_map);
                       ("clusters", s.clusters);
                       ("entrypoints", s.entrypoints);
                     ]
                   @ (match s.catalog with
                     | `List [] ->
                         [
                           ( "empty",
                             `Bool true );
                           ( "emptyReason",
                             `String
                               "no concept met the discovery threshold (a concept needs repeated phrases shared across pages); use knowledge_entrypoints and knowledge_pages_list to orient" );
                         ]
                     | _ -> []) ) );
             ])

  let discovery_all (t : t) ~(token : Store_sig.token)
      ~(boundary_type : string option) ~(source_mode : string option)
      ~(refresh : bool) : (Yojson.Safe.t, Err.t) result =
    let groups = ref [] and partial = ref [] and searched = ref 0 in
    let* () =
      if library_wanted ~boundary_type ~source_mode then
        let* bases = S.list_bases t.store in
        List.iter
          (fun (b : Store_sig.base) ->
            if is_memory b || b.removed_at <> None then ()
            else if not (has_cap token Store_sig.Read) then
              partial := partial_failure b.name "read capability required" :: !partial
            else
              match discovery t ~token ~kb:b.name ~refresh ~reindex:false with
              | Ok d ->
                  groups := d :: !groups;
                  incr searched
              | Error e -> partial := partial_failure b.name e.Err.message :: !partial)
          bases;
        Ok ()
      else Ok ()
    in
    let groups = List.rev !groups in
    Ok
      (`Assoc
         [
           ("searched", `Int !searched);
           ("total", `Int (List.length groups));
           ("groups", `List groups);
           ("partialFailures", `List (List.rev !partial));
         ])

  let resolve_content_address (t : t) ~(address : string) :
      (Yojson.Safe.t, Err.t) result =
    let* rows = S.lookup_ledger t.store ~address in
    match rows with
    | [] -> Error (Err.make Err.Not_found ("no content address " ^ address))
    | r :: _ ->
        Ok
          (`Assoc
             [
               ("address", `String r.address);
               ("knowledgeBase", `String r.knowledge_base);
               ("path", `String r.path);
               ("anchor", opt_string r.anchor);
               ("unit", `String r.unit);
               ("firstRevision", opt_string r.first_revision);
               ("lastRevision", opt_string r.last_revision);
               ("gitObject", opt_string r.git_object);
             ])

  let content_resolve (t : t) ~(token : Store_sig.token) ~(kb : string)
      ~(path : string) ~(revision : string option) :
      (Yojson.Safe.t, Err.t) result =
    ignore revision;
    let* b = get_base_checked t ~token ~kb in
    let* path = Ref_parse.normalize_path path in
    let* d = page_row t b path in
    let address = address_of_hash d.content_hash in
    Ok
      (`Assoc
         [
           ("path", `String d.path);
           ("content", `String d.content);
           ("revision", opt_string b.source_last_revision);
           ("contentAddress", opt_string address);
         ])

  (* ---- memory sync ---- *)

  (** Ensure the central sessions memory base exists: every transcript from
      every harness goes here; project is a metadata dimension, not a base.
      [owner] is the human principal that owns the personal memory. *)
  let ensure_sessions_base (t : t) ~(name : string) ~(owner : string) :
      (Store_sig.base, Err.t) result =
    match S.get_base t.store name with
    | Ok b -> Ok b
    | Error (e : Err.t) when e.Err.code = Err.Unknown_base ->
        let now = t.now_f () in
        let b : Store_sig.base =
          {
            id = Ids.random_hex 16;
            name;
            class_ = Store_sig.Memory;
            project_id = None;
            owner_principal = Some owner;
            source_mode = "session";
            boundary_type = "personal";
            source_config = `Assoc [ ("central", `Bool true) ];
            source_last_revision = None;
            source_status = "pending";
            active_generation = None;
            created_at = now;
            removed_at = None;
          }
        in
        let* b = S.ensure_base t.store b in
        let* _ =
          S.create_generation t.store
            {
              Store_sig.base_id = b.id;
              generation = 1;
              status = Store_sig.Active;
              extractor_version = Extractor.rake_v2_memory.version;
              processor_version = Version.hypertext_processor_version;
              config_hash = Extractor.rake_v2_memory.config_hash;
              source_revision = None;
              service_version = Version.service_version;
              content_root = None;
              counts = `Assoc [];
              validation = None;
              started_at = None;
              completed_at = Some now;
              activated_at = Some now;
              retired_at = None;
            }
        in
        let* () = S.set_active_generation t.store ~base_id:b.id 1 in
        S.get_base t.store name
    | Error e -> Error e

  let memory_sync (t : t) ?config () : (Yojson.Safe.t, Err.t) result =
    let* projects = S.list_projects t.store in
    let projects =
      List.filter (fun (p : Store_sig.project) -> p.removed_at = None) projects
    in
    let cfg =
      match config with
      | Some c -> c
      | None ->
          let c = Memory_source.config_of_env ~since:0. () in
          { c with Memory_source.now = t.now_f () }
    in
    let* () =
      (* The central sessions base is owned by the human principal
         (AGENTKB_SESSIONS_OWNER, default human:<$USER>). *)
      let owner =
        match cfg.Memory_source.sessions_owner with
        | Some o -> o
        | None -> "human:local"
      in
      let* _ = ensure_sessions_base t ~name:cfg.Memory_source.sessions_base ~owner in
      Ok ()
    in
    let module MS = Memory_source.For (S) in
    let* res = MS.sync_memory t.store ~projects ~config:cfg in
    let touched = Hashtbl.create 8 in
    List.iter
      (fun (w : Memory_source.t) ->
        Hashtbl.replace touched w.base.id (w.base, w.generation))
      res.written;
    let* () =
      let items = Hashtbl.fold (fun _ v acc -> v :: acc) touched [] in
      let rec loop = function
        | [] -> Ok ()
        | ((b : Store_sig.base), gen) :: rest ->
            let extractor = Extractor.rake_v2_memory in
            let* cands = collect_candidates t b gen extractor.version in
            let* docs =
              S.list_docs_under t.store ~base_id:b.id ~generation:gen
                ~area:"turns" ~prefix:""
            in
            let s =
              snapshot_of_candidates ~extractor ~page_count:(List.length docs)
                ~glossary:[] cands
            in
            let* () = S.put_snapshot t.store ~base_id:b.id ~generation:gen s in
            let* () =
              S.ensure_bm25_index t.store ~base_id:b.id ~generation:gen
                ~index_name:(bm25_index_name b.id gen)
            in
            loop rest
      in
      loop items
    in
    (* A memory base's source is the session transcripts; once a sync pass
       has run the source is synced (no revision: memory bases have none). *)
    let* () =
      match S.get_base t.store cfg.Memory_source.sessions_base with
      | Ok b when b.removed_at = None -> S.mark_source_synced t.store ~base_id:b.id
      | _ -> Ok ()
    in
    let* () =
      Hashtbl.fold
        (fun _ ((b : Store_sig.base), _) acc ->
          let* () = acc in
          S.mark_source_synced t.store ~base_id:b.id)
        touched (Ok ())
    in
    Ok
      (`Assoc
         [
           ("candidates", `Int res.candidates);
           ("changed", `Int res.changed);
           ("parsed", `Int res.parsed);
           ("remaining", `Int res.remaining);
           ("failed", `Int res.failed);
           ("unmapped", `Int res.unmapped);
           ("written", `Int (List.length res.written));
           ("bases", `Int (Hashtbl.length touched));
         ])

  (* ---- memory wake (session-start recall) ----

     A bounded, deterministic cover of one project's session memory: the
     newest [verbatim_lines] turns verbatim (title + request excerpt), older
     turns reduced to a deterministic one-line summary (request sentence —
     response sentence, computed by [Turn_summary], no model call).  The
     reading budget is a parameter of the view (lines / bytes), never a
     property of the stored turns, so changing it recomputes nothing.  The
     output is provisional history, not authority, and every turn is
     addressable by its pinned contentRef. *)

  let wake_line_budget = 40
  let wake_byte_budget = 12000
  let wake_min_bytes = 512
  let wake_max_bytes = 65536
  let wake_min_lines = 1
  let wake_max_lines = 200
  (* How many of the newest turns stay verbatim (handle + title + request
     excerpt); every older turn in the cover is rendered as its summary. *)
  let wake_verbatim_lines = 6

  let wake_opt_string (k : string) (j : Yojson.Safe.t) : string option =
    Json.string_opt k j

  let wake_excerpt (s : string) (max_bytes : int) : string =
    let s = String.trim s in
    if String.length s <= max_bytes then s
    else utf8_prefix s max_bytes ^ "…"

  let wake_request_text (content : string) : string =
    let prefix = "## Request\n\n" in
    let marker = "\n\n## Response\n\n" in
    let start = if String.starts_with ~prefix content then String.length prefix else 0 in
    let body = String.sub content start (String.length content - start) in
    let rec find i =
      if i + String.length marker > String.length body then None
      else if String.sub body i (String.length marker) = marker then Some i
      else find (i + 1)
    in
    match find 0 with
    | Some i -> String.sub body 0 i
    | None -> body

  let memory_wake (t : t) ~(token : Store_sig.token) ~(project : string option)
      ~(cwd : string option) ~(max_lines : int option)
      ~(max_bytes : int option) ~(verbatim_lines : int option) :
      (Yojson.Safe.t, Err.t) result =
    let* () =
      if has_cap token Store_sig.Memory then Ok ()
      else
        Error
          (Err.make Err.Memory_not_permitted
             "memory wake needs the memory capability")
    in
    let* projects = S.list_projects t.store in
    let projects =
      List.filter (fun (p : Store_sig.project) -> p.removed_at = None) projects
    in
    let by_cwd (p : Store_sig.project) =
      match cwd with
      | Some c -> Memory_source.project_for_cwd [ p ] c <> None || Memory_source.project_for_worktree [ p ] c <> None
      | None -> false
    in
    let selected =
      match project with
      | Some name ->
          let name = String.trim name in
          List.find_opt
            (fun (p : Store_sig.project) ->
              p.slug = name || Ids.memory_base_name p.slug = name)
            projects
          |> fun found ->
          (match found with
          | Some _ -> found
          | None -> List.find_opt by_cwd projects)
      | None -> (
          match cwd with
          | Some c -> Memory_source.project_for_cwd projects c |> fun p ->
              (match p with
              | Some p -> Some p
              | None -> Memory_source.project_for_worktree projects c)
          | None -> None)
    in
    let* selected =
      match selected with
      | Some p -> Ok (Some p)
      | None -> (
          (* No project matches this cwd: fall back to the central sessions
             base (every transcript; project is a metadata dimension). An
             explicit project name that names nothing is still an error. *)
          match project with
          | Some name ->
              Error
                (Err.make Err.Unknown_project
                   ("no registered project named " ^ name))
          | None -> Ok None)
    in
    let central_name = Memory_source.sessions_base_of_env () in
    let central =
      match S.get_base t.store central_name with
      | Ok b when is_memory b && b.removed_at = None -> Some b
      | _ -> None
    in
    let* b =
      match central with
      | Some b -> Ok b
      | None -> (
          match selected with
          | Some p -> get_base_checked t ~token ~kb:(Ids.memory_base_name p.slug)
          | None -> get_base_checked t ~token ~kb:central_name)
    in
    let* () = memory_base_allowed t ~token b in
    let gen = Option.value b.active_generation ~default:0 in
    let* docs =
      S.list_docs_under t.store ~base_id:b.id ~generation:gen ~area:"turns"
        ~prefix:""
    in
    let docs =
      List.filter
        (fun (d : Store_sig.search_doc) ->
          match memory_turn_handle d.path with Some _ -> true | None -> false)
        docs
    in
    (* In the central sessions base, prefer this session's project: the wake
       is about the project the agent is working on. Fall back to the whole
       base when the project has no turns yet. *)
    let docs =
      match (central, selected) with
      | Some _, Some p -> (
          let mine =
            List.filter
              (fun (d : Store_sig.search_doc) ->
                Json.string_opt "project" d.metadata = Some p.slug)
              docs
          in
          if mine = [] then docs else mine)
      | _ -> docs
    in
    let sorted =
      List.sort
        (fun (a : Store_sig.search_doc) (c : Store_sig.search_doc) ->
          let key (d : Store_sig.search_doc) =
            let s =
              match wake_opt_string "completedAt" d.metadata with
              | Some _ as s -> s
              | None -> wake_opt_string "startedAt" d.metadata
            in
            match s with
            | Some x -> (x, d.path)
            | None -> ("", d.path)
          in
          compare (key c) (key a))
        docs
    in
    let line_budget =
      opt_int max_lines ~default:wake_line_budget ~min:wake_min_lines
        ~max:wake_max_lines
    in
    let byte_budget =
      opt_int max_bytes ~default:wake_byte_budget ~min:wake_min_bytes
        ~max:wake_max_bytes
    in
    let rec take_lines n acc = function
      | _ when n <= 0 -> List.rev acc
      | [] -> List.rev acc
      | x :: rest -> take_lines (n - 1) (x :: acc) rest
    in
    let selected_docs = take_lines line_budget [] sorted in
    let total = List.length sorted in
    let verbatim =
      opt_int verbatim_lines ~default:wake_verbatim_lines ~min:0
        ~max:wake_max_lines
    in
    let make_entry i (d : Store_sig.search_doc) =
      let ref_ = memory_turn_ref b.name d.path in
      let address = address_of_hash d.content_hash in
      let handle = Option.value (memory_turn_handle d.path) ~default:"" in
      let is_verbatim = i < verbatim in
      let excerpt = wake_excerpt (wake_request_text d.content) 220 in
      let summary = Turn_summary.summarize d.content in
      let thread_id =
        match String.split_on_char '/' d.path with
        | [ "threads"; tid; _ ] -> tid
        | _ -> ""
      in
      let ts =
        match wake_opt_string "completedAt" d.metadata with
        | Some _ as s -> s
        | None -> wake_opt_string "startedAt" d.metadata
      in
      let base_fields =
        [
          ("class", `String "memory");
          ("base", `String b.name);
          ("generation", `Int gen);
          ("path", `String d.path);
          ("ref", `String ref_);
          ("handle", `String handle);
          ("contentRef", `String (with_content_address ref_ address));
          ("contentAddress", opt_string address);
          ("title", `String d.title);
          ("threadId", `String thread_id);
          ("timestamp", opt_string ts);
          ("provisional", `Bool true);
          ("tier", `String (if is_verbatim then "verbatim" else "summary"));
        ]
      in
      let fields =
        if is_verbatim then base_fields @ [ ("excerpt", `String excerpt) ]
        else
          base_fields
          @ [
              ("summary", `String summary.Turn_summary.gist);
              ("summaryWords", `List (List.map (fun w -> `String w) summary.words));
            ]
      in
      `Assoc fields
    in
    let entries = List.mapi make_entry selected_docs in
    let entries_json, _ =
      List.fold_left
        (fun (acc, size) j ->
          let n = String.length (Json.to_string j) in
          if size + n > byte_budget && acc <> [] then (acc, size)
          else (acc @ [ j ], size + n))
        ([], 0) entries
    in
    let kept = List.length entries_json in
    Ok
      (`Assoc
         [
           ("class", `String "memory");
           ("kind", `String "memory-wake");
           ( "project",
             match selected with
             | Some p ->
                 `Assoc
                   [
                     ("id", `String p.id);
                     ("slug", `String p.slug);
                     ("root", `String p.root_path);
                   ]
             | None -> `Null );
           ("base", `String b.name);
           ("generation", `Int gen);
           ("totalTurns", `Int total);
           ("returned", `Int kept);
           ("truncated", `Bool (kept < total));
           ("maxLines", `Int line_budget);
           ("maxBytes", `Int byte_budget);
           ("verbatimLines", `Int verbatim);
           ("authority", `String "provisional");
           ("note", `String "Session memory is provisional history, never authority. Confirm what you rely on against the library or the source.");
           ("entries", `List entries_json);
         ])

  let grant_memory (t : t) ~(token : Store_sig.token) ~(principal_id : string)
      ~(project_id : string) : (Yojson.Safe.t, Err.t) result =
    if not (has_cap token Store_sig.Admin_memory) then
      Error
        (Err.make (Err.Capability_required "admin:memory")
           "granting memory needs admin:memory")
    else
      let* () =
        S.grant_memory t.store ~principal_id ~project_id
          ~granted_by:token.principal_id
      in
      Ok
        (`Assoc
           [
             ("granted", `Bool true);
             ("principalId", `String principal_id);
             ("projectId", `String project_id);
           ])

  let revoke_memory_grant (t : t) ~(token : Store_sig.token)
      ~(principal_id : string) ~(project_id : string) :
      (Yojson.Safe.t, Err.t) result =
    if not (has_cap token Store_sig.Admin_memory) then
      Error
        (Err.make (Err.Capability_required "admin:memory")
           "revoking memory needs admin:memory")
    else
      let* () = S.revoke_memory_grant t.store ~principal_id ~project_id in
      Ok
        (`Assoc
           [
             ("revoked", `Bool true);
             ("principalId", `String principal_id);
             ("projectId", `String project_id);
           ])

  (* ---- projects ---- *)

  let is_git_checkout (root : string) : bool =
    Sys.file_exists (Filename.concat root ".git/HEAD")
    || Sys.file_exists (Filename.concat root ".git")

  let generation_of_blank (b : Store_sig.base) : Store_sig.generation =
    {
      base_id = b.id;
      generation = 1;
      status = Store_sig.Active;
      extractor_version =
        (if is_memory b then Extractor.rake_v2_memory.version
         else Extractor.rake_v2.version);
      processor_version = Version.hypertext_processor_version;
      config_hash =
        (if is_memory b then Extractor.rake_v2_memory.config_hash
         else Extractor.rake_v2.config_hash);
      source_revision = None;
      service_version = Version.service_version;
      content_root = None;
      counts = `Assoc [];
      validation = None;
      started_at = None;
      completed_at = None;
      activated_at = None;
      retired_at = None;
    }

  let register_project (t : t) ~(token : Store_sig.token) ~(root : string)
      ~(name : string option) ~(ref_ : string option) ~(path : string option)
      ~(description : string option) : (Yojson.Safe.t, Err.t) result =
    if not (has_cap token Store_sig.Admin_register) then
      Error
        (Err.make (Err.Capability_required "admin:register")
           "registering a project needs admin:register")
    else if not (is_git_checkout root) then
      Error (Err.make (Err.Invalid_argument "root") ("not a Git checkout: " ^ root))
    else
      let root =
        if String.length root > 1 && root.[String.length root - 1] = '/' then
          String.sub root 0 (String.length root - 1)
        else root
      in
      let slug =
        match name with
        | Some n -> Ids.slug_of_name n
        | None -> Ids.slug_of_name (Filename.basename root)
      in
      match slug with
      | None ->
          Error
            (Err.make (Err.Invalid_argument "name")
               "cannot derive a base name from the project name")
      | Some slug ->
          (* default: the whole repository; an explicit path (e.g. "docs")
             scopes the library to that subdirectory *)
          let path = Option.value path ~default:"" in
          let ref_ = Option.value ref_ ~default:(Git_source.default_ref ~root ()) in
          let memory_name = Ids.memory_base_name slug in
          let* existing_bases = S.list_bases t.store in
          let clash =
            List.exists
              (fun (b : Store_sig.base) ->
                b.removed_at = None && (b.name = slug || b.name = memory_name))
              existing_bases
          in
          let* projects = S.list_projects t.store in
          let slug_clash =
            List.exists
              (fun (p : Store_sig.project) -> p.removed_at = None && p.slug = slug)
              projects
          in
          if clash || slug_clash then
            Error
              (Err.make Err.Conflict ("base name is already registered: " ^ slug))
          else
            let now = t.now_f () in
            let project : Store_sig.project =
              {
                id = Ids.random_hex 16;
                slug;
                root_path = root;
                git_common_dir = Some (Filename.concat root ".git");
                default_branch = Some ref_;
                docs_path = Some path;
                whole_repo = path = "";
                owner_principal = token.principal_id;
                removed_at = None;
              }
            in
            let* project = S.add_project t.store project in
            let docs_dir = Filename.concat root path in
            let docs_present =
              path = "" || (Sys.file_exists docs_dir && Sys.is_directory docs_dir)
            in
            let lib : Store_sig.base =
              {
                id = Ids.random_hex 16;
                name = slug;
                class_ = Store_sig.Library;
                project_id = Some project.id;
                owner_principal = None;
                source_mode = "git";
                boundary_type = "shared";
                source_config =
                  `Assoc
                    [
                      ("repoRoot", `String root);
                      ("ref", `String ref_);
                      ("path", `String path);
                      ("projectId", `String project.id);
                      ( "description",
                        `String
                          (Option.value description
                             ~default:
                               (if path = "" then
                                  "Project library of " ^ root ^ " (whole repository)"
                                else
                                  "Project library of " ^ root ^ " (" ^ path ^ "/)"))
                      );
                    ];
                source_last_revision = None;
                source_status = (if docs_present then "pending" else "absent");
                active_generation = None;
                created_at = now;
                removed_at = None;
              }
            in
            let* lib = S.ensure_base t.store lib in
            let mem : Store_sig.base =
              {
                id = Ids.random_hex 16;
                name = memory_name;
                class_ = Store_sig.Memory;
                project_id = Some project.id;
                owner_principal = Some token.principal_id;
                source_mode = "session";
                boundary_type = "personal";
                source_config =
                  `Assoc
                    [
                      ("projectId", `String project.id);
                      ("libraryBase", `String slug);
                    ];
                source_last_revision = None;
                source_status = "pending";
                active_generation = None;
                created_at = now;
                removed_at = None;
              }
            in
            let* mem = S.ensure_base t.store mem in
            let* _ =
              S.create_generation t.store
                {
                  (generation_of_blank lib) with
                  status = Store_sig.Active;
                  activated_at = Some now;
                  completed_at = Some now;
                }
            in
            let* _ =
              S.create_generation t.store
                {
                  (generation_of_blank mem) with
                  status = Store_sig.Active;
                  activated_at = Some now;
                  completed_at = Some now;
                }
            in
            let* () = S.set_active_generation t.store ~base_id:lib.id 1 in
            let* () = S.set_active_generation t.store ~base_id:mem.id 1 in
            let* lib = S.get_base_by_id t.store lib.id in
            let* mem = S.get_base_by_id t.store mem.id in
            Ok
              (`Assoc
                 [
                   ( "project",
                     `Assoc
                       [
                         ("id", `String project.id);
                         ("slug", `String project.slug);
                         ("name", `String project.slug);
                         ("root", `String project.root_path);
                         ("ref", opt_string project.default_branch);
                         ("path", opt_string project.docs_path);
                         ("ownerPrincipal", `String project.owner_principal);
                       ] );
                   ("base", manifest_json t lib);
                   ("memoryBase", `String mem.name);
                 ])

  let list_projects (t : t) ~(token : Store_sig.token) :
      (Yojson.Safe.t, Err.t) result =
    if not (has_cap token Store_sig.Read) then
      Error
        (Err.make (Err.Capability_required "read")
           "this operation needs the read capability")
    else
      let* projects = S.list_projects t.store in
      let* bases = S.list_bases t.store in
      let projects =
        List.filter
          (fun (p : Store_sig.project) -> p.removed_at = None)
          projects
      in
      let json =
        List.map
          (fun (p : Store_sig.project) ->
            let lib =
              List.find_opt
                (fun (b : Store_sig.base) ->
                  b.project_id = Some p.id && not (is_memory b))
                bases
            in
            let mem =
              List.find_opt
                (fun (b : Store_sig.base) -> b.project_id = Some p.id && is_memory b)
                bases
            in
            `Assoc
              [
                ("id", `String p.id);
                ("slug", `String p.slug);
                ("name", `String p.slug);
                ("root", `String p.root_path);
                ("ref", opt_string p.default_branch);
                ("path", opt_string p.docs_path);
                ( "libraryBase",
                  opt_string (Option.map (fun (b : Store_sig.base) -> b.name) lib)
                );
                ( "memoryBase",
                  opt_string (Option.map (fun (b : Store_sig.base) -> b.name) mem)
                );
                ( "revision",
                  opt_string
                    (match lib with
                    | Some b -> b.source_last_revision
                    | None -> None) );
                ( "status",
                  `String
                    (match lib with Some b -> b.source_status | None -> "absent") );
              ])
          projects
      in
      Ok (`Assoc [ ("projects", `List json) ])

  let remove_project (t : t) ~(token : Store_sig.token) ~(id : string) :
      (Yojson.Safe.t, Err.t) result =
    if not (has_cap token Store_sig.Admin_register) then
      Error
        (Err.make (Err.Capability_required "admin:register")
           "removing a project needs admin:register")
    else
      let* p =
        match S.get_project t.store id with
        | Ok p -> Ok p
        | Error _ -> Error (Err.make Err.Unknown_project ("project not found: " ^ id))
      in
      let* bases = S.list_bases t.store in
      let owned =
        List.filter (fun (b : Store_sig.base) -> b.project_id = Some p.id) bases
      in
      let* jobs = S.list_jobs t.store ~limit:1000 in
      let open_job =
        List.find_opt
          (fun (j : Store_sig.job) ->
            (j.status = Store_sig.Queued || j.status = Store_sig.Running)
            && List.exists (fun (b : Store_sig.base) -> b.id = j.base_id) owned)
          jobs
      in
      (match open_job with
      | Some j ->
          Error
            (Err.make Err.Conflict
               (Printf.sprintf "project %s has an open job %Ld" p.slug j.id))
      | None ->
          let* _ = S.remove_project t.store p.id in
          let* () =
            let rec loop = function
              | [] -> Ok ()
              | (b : Store_sig.base) :: rest ->
                  if b.removed_at <> None then loop rest
                  else
                    let* _ = S.remove_base t.store b.name in
                    loop rest
            in
            loop owned
          in
          Ok
            (`Assoc
               [ ("removed", `Bool true); ("project", `String p.slug) ]))

  let remove_base (t : t) ~(token : Store_sig.token) ~(kb : string) :
      (Yojson.Safe.t, Err.t) result =
    if not (has_cap token Store_sig.Admin_register) then
      Error
        (Err.make (Err.Capability_required "admin:register")
           "removing a base needs admin:register")
    else
      let* b =
        match S.get_base t.store kb with
        | Ok b -> Ok b
        | Error _ -> Error (Err.make Err.Unknown_base ("knowledge base not found: " ^ kb))
      in
      let* _ = S.remove_base t.store b.name in
      Ok (`Assoc [ ("removed", `Bool true); ("base", `String b.name) ])

  let list_bases (t : t) ~(token : Store_sig.token) :
      (Yojson.Safe.t, Err.t) result =
    let* bases = S.list_bases t.store in
    let visible =
      List.filter
        (fun (b : Store_sig.base) ->
          b.removed_at = None
          && if is_memory b then has_cap token Store_sig.Memory
             else has_cap token Store_sig.Read)
        bases
    in
    Ok (`Assoc [ ("bases", `List (List.map (manifest_json t) visible)) ])

  let generations (t : t) ~(token : Store_sig.token) ~(kb : string) :
      (Yojson.Safe.t, Err.t) result =
    let* b = get_base_checked t ~token ~kb in
    let* gens = S.list_generations t.store ~base_id:b.id in
    let gens =
      List.sort
        (fun (a : Store_sig.generation) (c : Store_sig.generation) ->
          compare c.generation a.generation)
        gens
    in
    let gens = List.filteri (fun i _ -> i < 20) gens in
    Ok
      (`Assoc
         [
           ("knowledgeBase", `String b.name);
           ("activeGeneration", opt_int_j b.active_generation);
           ( "generations",
             `List
               (List.map
                  (fun (g : Store_sig.generation) ->
                    `Assoc
                      [
                        ("generation", `Int g.generation);
                        ( "status",
                          `String
                            (match g.status with
                            | Store_sig.Building -> "building"
                            | Validating -> "validating"
                            | Active -> "active"
                            | Retired -> "retired"
                            | Failed -> "failed") );
                        ("extractorVersion", `String g.extractor_version);
                        ("processorVersion", `String g.processor_version);
                        ("configHash", `String g.config_hash);
                        ("sourceRevision", opt_string g.source_revision);
                        ("counts", g.counts);
                        ("validation", (match g.validation with Some v -> v | None -> `Assoc []));
                        ("startedAt", opt_float g.started_at);
                        ("completedAt", opt_float g.completed_at);
                        ("activatedAt", opt_float g.activated_at);
                        ("retiredAt", opt_float g.retired_at);
                        ("contentRoot", opt_string g.content_root);
                      ])
                  gens) );
         ])

  (* ---- jobs, status ---- *)

  let enqueue_rebuild (t : t) ~(token : Store_sig.token) ~(kb : string)
      ~(extractor_version : string option) ~(reason : string option) :
      (Yojson.Safe.t, Err.t) result =
    if not (has_cap token Store_sig.Admin_register) then
      Error
        (Err.make (Err.Capability_required "admin:register")
           "rebuild needs admin:register")
    else
      let* b = S.get_base t.store kb in
      let* job =
        Jobs.enqueue_rebuild (module S) t.store ~base_id:b.id ~base_name:b.name
          ?extractor_version ?reason ()
      in
      Ok
        (`Assoc
           [
             ("jobId", `Intlit (Int64.to_string job.id));
             ("kind", `String "rebuild");
           ])

  let enqueue_sync (t : t) ~(token : Store_sig.token) ~(kb : string)
      ~(force : bool) : (Yojson.Safe.t, Err.t) result =
    if not (has_cap token Store_sig.Admin_register) then
      Error
        (Err.make (Err.Capability_required "admin:register")
           "sync needs admin:register")
    else
      let* b = S.get_base t.store kb in
      let* job =
        Jobs.enqueue_sync (module S) t.store ~base_id:b.id ~base_name:b.name
          ~force ()
      in
      Ok
        (`Assoc
           [ ("jobId", `Intlit (Int64.to_string job.id)); ("kind", `String "sync") ])

  let enqueue_memory_sync_job (t : t) ~(token : Store_sig.token) :
      (Yojson.Safe.t, Err.t) result =
    if not (has_cap token Store_sig.Admin_register) then
      Error
        (Err.make (Err.Capability_required "admin:register")
           "memory sync needs admin:register")
    else
      let* job = Jobs.enqueue_memory_sync (module S) t.store ~payload:(`Assoc []) () in
      Ok
        (`Assoc
           [
             ("jobId", `Intlit (Int64.to_string job.id));
             ("kind", `String "memory-sync");
           ])

  let jobs_list (t : t) ~(token : Store_sig.token) ~(limit : int option)
      ~(status : string option) : (Yojson.Safe.t, Err.t) result =
    if not (has_cap token Store_sig.Read) then
      Error
        (Err.make (Err.Capability_required "read")
           "this operation needs the read capability")
    else
      let lim = clamp (Option.value limit ~default:50) ~min:1 ~max:100 in
      let* counts = S.job_counts t.store in
      let* jobs = S.list_jobs t.store ~limit:lim in
      let jobs =
        match status with
        | None -> jobs
        | Some st ->
            List.filter (fun (j : Store_sig.job) -> Jobs.string_of_status j.status = st) jobs
      in
      Ok
        (`Assoc
           [
             ("counts", `Assoc (List.map (fun (k, v) -> (k, `Int v)) counts));
             ("jobs", `List (List.map Jobs.job_to_json jobs));
           ])

  let health (t : t) : (Yojson.Safe.t, Err.t) result =
    let* sv = S.schema_version t.store in
    let* bases = S.list_bases t.store in
    let* counts = S.job_counts t.store in
    let queued =
      List.fold_left
        (fun acc (k, v) -> if k = "queued" || k = "running" then acc + v else acc)
        0 counts
    in
    Ok
      (`Assoc
         [
           ("ok", `Bool true);
           ("version", `String Version.service_version);
           ("schemaVersion", `Int sv);
           ("bases", `Int (List.length bases));
           ("indexer", `Assoc [ ("state", `String (if queued > 0 then "queued" else "idle")) ]);
         ])

  let status (t : t) ~(token : Store_sig.token) : (Yojson.Safe.t, Err.t) result =
    if not (has_cap token Store_sig.Read) then
      Error
        (Err.make (Err.Capability_required "read") "status needs the read capability")
    else
      let* bases = S.list_bases t.store in
      let* jobs = S.list_jobs t.store ~limit:50 in
      let* counts = S.job_counts t.store in
      let count st = Option.value (List.assoc_opt st counts) ~default:0 in
      let failed_recent =
        List.fold_left
          (fun acc (j : Store_sig.job) ->
            match j.status with
            | Store_sig.Failed -> acc + 1
            | _ -> acc)
          0 jobs
      in
      let bases_json =
        List.filter
          (fun (b : Store_sig.base) -> b.removed_at = None && not (is_memory b))
          bases
        |> List.map (fun (b : Store_sig.base) ->
               let gens =
                 match S.list_generations t.store ~base_id:b.id with
                 | Ok l -> l
                 | Error _ -> []
               in
               `Assoc
                 [
                   ("name", `String b.name);
                   ("class", `String (knowledge_class_of b));
                   ("activeGeneration", opt_int_j b.active_generation);
                   ("revision", opt_string b.source_last_revision);
                   ("status", `String b.source_status);
                   ("generations", `Int (List.length gens));
                 ])
      in
      let memory_bases =
        List.filter
          (fun (b : Store_sig.base) -> b.removed_at = None && is_memory b)
          bases
        |> List.map (fun (b : Store_sig.base) -> `String b.name)
      in
      Ok
        (`Assoc
           [
             ("database", `Assoc [ ("state", `String "ready"); ("error", `Null) ]);
             ("bases", `List bases_json);
             ( "memory",
               `Assoc
                 [
                   ("enabled", `Bool true);
                   ("retentionDays", `Null);
                   ("bases", `List memory_bases);
                   ("lastScheduledAt", `Null);
                 ] );
             ( "indexer",
               `Assoc
                 [
                   ( "state",
                     `String
                       (if count "running" > 0 then "indexing"
                        else if count "queued" > 0 then "queued"
                        else "idle") );
                   ("current", `Null);
                   ("queued", `Int (count "queued"));
                   ("deferred", `Int 0);
                   ("failedRecent", `Int failed_recent);
                   ("lastError", `Null);
                   ("updatedAt", `Float (t.now_f ()));
                 ] );
           ])

  (* ---- indexer handler ---- *)

  let service_token () : Store_sig.token =
    {
      token_id = "service:indexer";
      token_hash = "";
      principal_id = "service:indexer";
      capabilities = [ Store_sig.Admin; Store_sig.Read; Store_sig.Memory ];
      project_scope = None;
      memory_owner = None;
      expires_at = None;
      revoked_at = None;
    }

  let run_job (t : t) (job : Store_sig.job) ?(checkpoint = fun _ -> ()) () :
      (Jobs.outcome, Err.t) result =
    (* memory-sync is project-wide and has no knowledge_base_id; the other job
       kinds name a base (the payload's "base" for retire, the row's base for
       rebuild/sync). *)
    let base () = S.get_base_by_id t.store job.base_id in
    match job.kind with
    | Store_sig.Memory_sync -> (
        match memory_sync t () with
        | Ok r -> Ok (Jobs.Done r)
        | Error e -> Error e)
    | Store_sig.Rebuild -> (
        let* b = base () in
        let name =
          match Json.string_opt "base" job.payload with
          | Some n -> n
          | None -> b.name
        in
        let extractor_version = Json.string_opt "extractorVersion" job.payload in
        let reason = Json.string_opt "reason" job.payload in
        match
          rebuild_generation t ~kb:name ?extractor_version ?reason
            ~on_progress:(fun p -> checkpoint p) ()
        with
        | Ok r -> Ok (Jobs.Done r)
        | Error e -> Error e)
    | Store_sig.Retire -> (
        let name = Json.string_opt "name" job.payload in
        match retire_generations t ?name () with
        | Ok r -> Ok (Jobs.Done r)
        | Error e -> Error e)
    | Store_sig.Sync -> (
        match Json.string_opt "base" job.payload with
        | None -> Error (Err.make (Err.Invalid_argument "payload") "sync job payload names no base")
        | Some name ->
            let tok = service_token () in
            let force = Option.value (Json.bool_opt "force" job.payload) ~default:false in
            match sync_library t ~token:tok ~kb:name ~force with
            | Ok r -> Ok (Jobs.Done r)
            | Error e -> Error e)

  (* ---- auth ---- *)

  let authenticate (t : t) (raw : string) :
      (Store_sig.token * Store_sig.principal, Err.t) result =
    let* tok = Token.verify ~now:t.now_f (module S) t.store raw in
    match S.get_principal t.store tok.principal_id with
    | Ok (Some p) -> Ok (tok, p)
    | Ok None ->
        Error
          (Err.make Err.Forbidden
             ("token principal not found: " ^ tok.principal_id))
    | Error e -> Error e
end

(* ---- concrete handles ---- *)

module Fake = Make (Store_fake)
module Pg = Make (Store_pg)

let mint_token : type a. (module Store_sig.S with type t = a) -> a ->
    token:Store_sig.token -> principal_id:string ->
    capabilities:Store_sig.capability list -> project_scope:string list option ->
    memory_owner:string option -> expires_at:float option ->
    (Yojson.Safe.t, Err.t) result =
 fun (module S : Store_sig.S with type t = a) store ~token ~principal_id
     ~capabilities ~project_scope ~memory_owner ~expires_at ->
  if not (Token.has token Store_sig.Admin_tokens) then
    Error
      (Err.make (Err.Capability_required "admin:tokens")
         "minting a token needs admin:tokens")
  else
    let raw, tok =
      Token.mint ~principal_id ~capabilities ?project_scope ?memory_owner
        ?expires_at ()
    in
    match S.insert_token store tok with
    | Error e -> Error e
    | Ok () ->
        Ok
          (`Assoc
             [
               ("token", `String raw);
               ("tokenId", `String tok.token_id);
               ("principalId", `String tok.principal_id);
               ( "capabilities",
                 `List
                   (List.map
                      (fun c -> `String (Token.capability_name c))
                      tok.capabilities) );
             ])

let revoke_token : type a. (module Store_sig.S with type t = a) -> a ->
    token:Store_sig.token -> token_id:string -> (Yojson.Safe.t, Err.t) result =
 fun (module S : Store_sig.S with type t = a) store ~token ~token_id ->
  if not (Token.has token Store_sig.Admin_tokens) then
    Error
      (Err.make (Err.Capability_required "admin:tokens")
         "revoking a token needs admin:tokens")
  else
    let* () = S.revoke_token store ~token_id in
    Ok (`Assoc [ ("revoked", `Bool true); ("tokenId", `String token_id) ])

(* ---- HTTP adapter ---- *)

module To_api (S : Store_sig.S) = struct
  let of_handle (svc : Make(S).t) : Http.Api.t =
  let open Make(S) in
  let tok (ctx : Http.ctx) = ctx.Http.token in
  let get_base_checked ~token ~kb = get_base_checked svc ~token ~kb in
  let get_base_json ~token ~kb =
    let* b = get_base_checked ~token ~kb in
    Ok (manifest_json svc b)
  in
  {
    Http.Api.authenticate =
      (fun raw ->
        match authenticate svc raw with
        | Ok (token, principal) -> Ok { Http.token; principal }
        | Error e -> Error e);
    health = (fun () -> health svc);
    list_bases = (fun ~ctx () -> list_bases svc ~token:(tok ctx));
    get_base = (fun ~ctx ~kb -> get_base_json ~token:(tok ctx) ~kb);
    pages_list =
      (fun ~ctx ~kb ~path ~limit ~offset ->
        pages_list svc ~token:(tok ctx) ~kb ~path ~limit ~offset);
    read_page =
      (fun ~ctx ~kb ~path ~max_bytes ->
        read_page svc ~token:(tok ctx) ~kb ~path ~max_bytes);
    read_ref =
      (fun ~ctx ~ref_ ~max_bytes -> read_ref svc ~token:(tok ctx) ~ref_ ~max_bytes);
    search =
      (fun ~ctx ~kb ~q ~limit ~project ~engine ~origin ->
        search_one svc ~token:(tok ctx) ~kb ~query:q
          ~limit:(Option.value limit ~default:20)
          ~filter:{ f_project = project; f_engine = engine; f_origin = origin } ());
    search_all =
      (fun ~ctx ~q ~limit ~per_kb_limit ~boundary_type ~source_mode ~project
           ~engine ~origin ->
        let mem =
          boundary_type = Some "personal" || source_mode = Some "session"
        in
        search_all svc ~token:(tok ctx) ~query:q
          ~limit:(Option.value limit ~default:(if mem then 60 else 50))
          ~per_kb_limit:
            (Option.value per_kb_limit ~default:(if mem then 8 else 5))
          ~boundary_type ~source_mode
          ~filter:{ f_project = project; f_engine = engine; f_origin = origin } ());
    discovery =
      (fun ~ctx ~kb ~refresh ~reindex ->
        discovery svc ~token:(tok ctx) ~kb ~refresh ~reindex);
    discovery_all =
      (fun ~ctx ~boundary_type ~source_mode ~refresh ->
        discovery_all svc ~token:(tok ctx) ~boundary_type ~source_mode ~refresh);
    page_links =
      (fun ~ctx ~kb ~path ~resolve ->
        links svc ~token:(tok ctx) ~kb ~path ~resolve);
    links_ref =
      (fun ~ctx ~ref_ ~resolve ->
        match Ref_parse.parse ref_ with
        | Ok (Ref_parse.Ref k) ->
            links svc ~token:(tok ctx) ~kb:k.knowledge_base ~path:k.path ~resolve
        | Ok _ -> Error (Err.make Err.Bad_ref "not a knowledge page reference")
        | Error e -> Error e);
    hypertext_ref =
      (fun ~ctx ~ref_ ->
        match Ref_parse.parse ref_ with
        | Ok (Ref_parse.Ref k) ->
            hypertext svc ~token:(tok ctx) ~kb:k.knowledge_base ~path:k.path
        | Ok _ -> Error (Err.make Err.Bad_ref "not a knowledge page reference")
        | Error e -> Error e);
    backlinks_ref =
      (fun ~ctx ~ref_ ~limit ->
        match Ref_parse.parse ref_ with
        | Ok (Ref_parse.Ref k) ->
            backlinks svc ~token:(tok ctx) ~kb:k.knowledge_base ~path:k.path
              ~limit
        | Ok _ -> Error (Err.make Err.Bad_ref "not a knowledge page reference")
        | Error e -> Error e);
    entrypoints =
      (fun ~ctx ~kb ~limit -> entrypoints svc ~token:(tok ctx) ~kb ~limit);
    unresolved =
      (fun ~ctx ~kb ~limit -> unresolved svc ~token:(tok ctx) ~kb ~limit);
    graph = (fun ~ctx ~kb ~type_ -> graph svc ~token:(tok ctx) ~kb ~type_);
    write_page =
      (fun ~ctx ~kb ~page ~content ->
        ignore (ctx, page, content);
        Error
          (Err.make Err.Read_only
             (Printf.sprintf
                "\"%s\" is a Git-sourced project library and read-only here; write-back is a Git change"
                kb)));
    status = (fun ~ctx () -> status svc ~token:(tok ctx));
    projects_list = (fun ~ctx () -> list_projects svc ~token:(tok ctx));
    project_register =
      (fun ~ctx ~root ~name ~ref_ ~path ~description ->
        register_project svc ~token:(tok ctx) ~root ~name ~ref_ ~path
          ~description);
    project_remove =
      (fun ~ctx ~id -> remove_project svc ~token:(tok ctx) ~id);
    base_remove = (fun ~ctx ~kb -> remove_base svc ~token:(tok ctx) ~kb);
    sync = (fun ~ctx ~kb ~force -> sync_library svc ~token:(tok ctx) ~kb ~force);
    rebuild =
      (fun ~ctx ~kb ~extractor_version ~reason ->
        enqueue_rebuild svc ~token:(tok ctx) ~kb ~extractor_version ~reason);
    generations =
      (fun ~ctx ~kb -> generations svc ~token:(tok ctx) ~kb);
    jobs = (fun ~ctx ~limit ~status -> jobs_list svc ~token:(tok ctx) ~limit ~status);
    content_resolve =
      (fun ~ctx ~kb ~path ~revision ->
        content_resolve svc ~token:(tok ctx) ~kb ~path ~revision);
    memory_sync = (fun ~ctx () -> enqueue_memory_sync_job svc ~token:(tok ctx));
    memory_wake =
      (fun ~ctx ~project ~cwd ~max_lines ~max_bytes ~verbatim_lines ->
        memory_wake svc ~token:(tok ctx) ~project ~cwd ~max_lines ~max_bytes
          ~verbatim_lines);
  }
end
