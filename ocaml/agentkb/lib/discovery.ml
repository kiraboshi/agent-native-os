(** Discovery snapshot; see the .mli. *)

type input = {
  extractor_version : string;
  config_hash : string;
  content_revision : string option;
  page_count : int;
  glossary : string list;
  candidates : Store_sig.phrase_candidate list;
}

let round3 x = Float.round (x *. 1000.) /. 1000.

let normalize_key = Extractor.normalize_concept_key

let config_hash ~extractor_version ~glossary =
  let glossary = List.sort String.compare glossary in
  let j =
    `Assoc
      [
        ("extractor_version", `String extractor_version);
        ("glossary", `List (List.map (fun t -> `String t) glossary));
      ]
  in
  Content_address.digest_bytes (Yojson.Safe.to_string j)

let content_revision (candidates : Store_sig.phrase_candidate list) =
  let parts =
    List.map
      (fun (c : Store_sig.phrase_candidate) ->
        Printf.sprintf "%s:%s:%s:%.6g:%d" c.path c.content_hash c.normalized_phrase c.score c.frequency)
      candidates
  in
  Content_address.digest_bytes (String.concat "|" parts)

let label_for_concept key =
  let acronyms = [ "api"; "cli"; "fga"; "ssh"; "sdk"; "oidc" ] in
  let words = String.split_on_char ' ' key |> List.filter (fun w -> w <> "") in
  let cap w =
    if String.length w >= 2 && String.length w <= 3 && List.mem w acronyms then String.uppercase_ascii w
    else String.make 1 (Char.uppercase_ascii w.[0]) ^ String.sub w 1 (String.length w - 1)
  in
  String.concat " " (List.map cap words)

type alias = {
  phrase : string;
  normalized_phrase : string;
  mutable score : float;
  mutable occurrences : int;
  page_paths : (string, unit) Hashtbl.t;
}

type evidence = { path : string; phrase : string; score : float; frequency : int }

type concept = {
  key : string;
  label : string;
  mutable score : float;
  mutable occurrences : int;
  page_paths : (string, unit) Hashtbl.t;
  aliases : (string, alias) Hashtbl.t;
  mutable evidence : evidence list;
}

let sorted_set tbl =
  Hashtbl.fold (fun k () acc -> k :: acc) tbl [] |> List.sort String.compare

let aggregate (candidates : Store_sig.phrase_candidate list) =
  let by_key : (string, concept) Hashtbl.t = Hashtbl.create 64 in
  List.iter
    (fun (row : Store_sig.phrase_candidate) ->
      let key = if row.concept_key <> "" then row.concept_key else normalize_key row.normalized_phrase in
      if key <> "" then (
        let c =
          match Hashtbl.find_opt by_key key with
          | Some c -> c
          | None ->
              let c =
                {
                  key;
                  label = label_for_concept key;
                  score = 0.;
                  occurrences = 0;
                  page_paths = Hashtbl.create 4;
                  aliases = Hashtbl.create 4;
                  evidence = [];
                }
              in
              Hashtbl.replace by_key key c;
              c
        in
        c.score <- c.score +. row.score;
        c.occurrences <- c.occurrences + row.frequency;
        Hashtbl.replace c.page_paths row.path ();
        let a =
          match Hashtbl.find_opt c.aliases row.normalized_phrase with
          | Some a -> a
          | None ->
              let a =
                {
                  phrase = row.phrase;
                  normalized_phrase = row.normalized_phrase;
                  score = 0.;
                  occurrences = 0;
                  page_paths = Hashtbl.create 4;
                }
              in
              Hashtbl.replace c.aliases row.normalized_phrase a;
              a
        in
        a.score <- a.score +. row.score;
        a.occurrences <- a.occurrences + row.frequency;
        Hashtbl.replace a.page_paths row.path ();
        c.evidence <- { path = row.path; phrase = row.phrase; score = row.score; frequency = row.frequency } :: c.evidence))
    candidates;
  Hashtbl.fold (fun _ c acc -> c :: acc) by_key []

let compare_concepts a b =
  let c = Float.compare b.score a.score in
  if c <> 0 then c
  else
    let c = compare (Hashtbl.length b.page_paths) (Hashtbl.length a.page_paths) in
    if c <> 0 then c
    else
      let c = compare b.occurrences a.occurrences in
      if c <> 0 then c else String.compare a.key b.key

let concept_json ~rank (c : concept) =
  let page_paths = sorted_set c.page_paths in
  let aliases =
    Hashtbl.fold (fun _ (a : alias) acc -> a :: acc) c.aliases []
    |> List.sort (fun (a : alias) (b : alias) ->
           let c = Float.compare b.score a.score in
           if c <> 0 then c
           else
             let c = compare (Hashtbl.length b.page_paths) (Hashtbl.length a.page_paths) in
             if c <> 0 then c
             else
               let c = compare b.occurrences a.occurrences in
               if c <> 0 then c else String.compare a.normalized_phrase b.normalized_phrase)
    |> List.map (fun (a : alias) ->
           `Assoc
             [
               ("phrase", `String a.phrase);
               ("normalizedPhrase", `String a.normalized_phrase);
               ("score", `Float (round3 a.score));
               ("occurrences", `Int a.occurrences);
               ("pageCount", `Int (Hashtbl.length a.page_paths));
             ])
  in
  let evidence =
    List.sort
      (fun (a : evidence) (b : evidence) ->
        let c = Float.compare b.score a.score in
        if c <> 0 then c
        else
          let c = compare b.frequency a.frequency in
          if c <> 0 then c
          else
            let c = String.compare a.path b.path in
            if c <> 0 then c else String.compare a.phrase b.phrase)
      c.evidence
    |> List.map (fun (e : evidence) ->
           `Assoc
             [
               ("path", `String e.path);
               ("phrase", `String e.phrase);
               ("score", `Float (round3 e.score));
               ("frequency", `Int e.frequency);
             ])
  in
  `Assoc
    [
      ("rank", `Int rank);
      ("key", `String c.key);
      ("label", `String c.label);
      ("score", `Float (round3 c.score));
      ("occurrences", `Int c.occurrences);
      ("pageCount", `Int (List.length page_paths));
      ("pagePaths", `List (List.map (fun p -> `String p) page_paths));
      ("aliases", `List aliases);
      ("evidence", `List evidence);
    ]

let intersection a b =
  let bs = Hashtbl.create 8 in
  List.iter (fun x -> Hashtbl.replace bs x ()) b;
  List.filter (fun x -> Hashtbl.mem bs x) a |> List.sort_uniq String.compare

let shared_pages a b = intersection (sorted_set a.page_paths) (sorted_set b.page_paths)

let edge_weight shared source target =
  round3 (float_of_int shared /. float_of_int (max 1 (min (Hashtbl.length source.page_paths) (Hashtbl.length target.page_paths))))

(* concept map: top 5 concepts, co-occurrence edges when they share >= 1 page *)
let concept_map (catalog : concept list) =
  let top = List.filteri (fun i _ -> i < 5) catalog in
  let concepts =
    List.mapi
      (fun i c ->
        let ev = concept_json ~rank:(i + 1) c in
        let aliases = match Json.member_opt "aliases" ev with Some (`List l) -> List.filteri (fun j _ -> j < 5) l | _ -> [] in
        let evidence = match Json.member_opt "evidence" ev with Some (`List l) -> List.filteri (fun j _ -> j < 3) l | _ -> [] in
        `Assoc
          [
            ("rank", `Int (i + 1));
            ("key", `String c.key);
            ("label", `String c.label);
            ("score", `Float (round3 c.score));
            ("occurrences", `Int c.occurrences);
            ("pageCount", `Int (Hashtbl.length c.page_paths));
            ("aliases", `List aliases);
            ("evidence", `List evidence);
          ])
      top
  in
  let arr = Array.of_list top in
  let edges = ref [] in
  for i = 0 to Array.length arr - 1 do
    for j = i + 1 to Array.length arr - 1 do
      let s = arr.(i) and t = arr.(j) in
      let sp = shared_pages s t in
      if sp <> [] then
        edges :=
          `Assoc
            [
              ("sourceKey", `String s.key);
              ("targetKey", `String t.key);
              ("relation", `String "co_occurs");
              ("sharedPageCount", `Int (List.length sp));
              ("sharedPages", `List (List.filteri (fun k _ -> k < 5) (List.map (fun p -> `String p) sp)));
              ("weight", `Float (edge_weight (List.length sp) s t));
            ]
          :: !edges
    done
  done;
  let edges =
    List.sort
      (fun a b ->
        let get k j = match Json.member_opt k j with Some (`Int n) -> n | _ -> 0 in
        let getf k j = match Json.member_opt k j with Some (`Float f) -> f | _ -> 0. in
        let gets k j = match Json.member_opt k j with Some (`String s) -> s | _ -> "" in
        let c = compare (get "sharedPageCount" b) (get "sharedPageCount" a) in
        if c <> 0 then c
        else
          let c = Float.compare (getf "weight" b) (getf "weight" a) in
          if c <> 0 then c
          else
            let c = String.compare (gets "sourceKey" a) (gets "sourceKey" b) in
            if c <> 0 then c else String.compare (gets "targetKey" a) (gets "targetKey" b))
      !edges
  in
  `Assoc [ ("concepts", `List concepts); ("edges", `List edges) ]

let build_clusters (catalog : concept list) =
  (* co-occurrence edges with >= 2 shared pages *)
  let arr = Array.of_list catalog in
  let edges = ref [] in
  for i = 0 to Array.length arr - 1 do
    for j = i + 1 to Array.length arr - 1 do
      let s = arr.(i) and t = arr.(j) in
      let sp = shared_pages s t in
      if List.length sp >= 2 then
        edges :=
          (s.key, t.key, List.length sp, sp, edge_weight (List.length sp) s t)
          :: !edges
    done
  done;
  let edges = List.rev !edges in
  let adjacency : (string, (string, unit) Hashtbl.t) Hashtbl.t = Hashtbl.create 32 in
  let add_adj (a : string) (b : string) =
    let s = match Hashtbl.find_opt adjacency a with Some s -> s | None -> Hashtbl.create 4 in
    Hashtbl.replace s b ();
    Hashtbl.replace adjacency a s
  in
  List.iter (fun (s, t, _, _, _) -> add_adj s t; add_adj t s) edges;
  let concept_by_key = Hashtbl.create 32 in
  List.iter (fun c -> Hashtbl.replace concept_by_key c.key c) catalog;
  let visited = Hashtbl.create 32 in
  let walk start =
    let stack = ref [ start ] in
    let keys = ref [] in
    while !stack <> [] do
      let k = List.hd !stack in
      stack := List.tl !stack;
      if not (Hashtbl.mem visited k) then (
        Hashtbl.replace visited k ();
        keys := k :: !keys;
        match Hashtbl.find_opt adjacency k with
        | Some nbrs ->
            let ns = Hashtbl.fold (fun n () acc -> n :: acc) nbrs [] |> List.sort String.compare |> List.rev in
            List.iter (fun n -> if not (Hashtbl.mem visited n) then stack := n :: !stack) ns
        | None -> ())
    done;
    List.sort String.compare !keys
  in
  let clusters = ref [] in
  List.iter
    (fun c ->
      if (not (Hashtbl.mem visited c.key)) && Hashtbl.mem adjacency c.key then (
        let keys = walk c.key in
        if List.length keys >= 2 then (
          let concepts =
            List.filter_map (fun k -> Hashtbl.find_opt concept_by_key k) keys
            |> List.sort compare_concepts
          in
          let comp_edges =
            List.filter (fun (s, t, _, _, _) -> List.mem s keys && List.mem t keys) edges
          in
          let label_concept = List.hd concepts in
          let score =
            round3
              (List.fold_left (fun acc (c : concept) -> acc +. c.score) 0. concepts
              +. List.fold_left (fun acc (_, _, _, _, w) -> acc +. w) 0. comp_edges)
          in
          let pages =
            let pages : (string, (string, unit) Hashtbl.t) Hashtbl.t = Hashtbl.create 16 in
            List.iter
              (fun (c : concept) ->
                Hashtbl.iter
                  (fun p () ->
                    let set = match Hashtbl.find_opt pages p with Some s -> s | None -> Hashtbl.create 4 in
                    Hashtbl.replace set c.key ();
                    Hashtbl.replace pages p set)
                  c.page_paths)
              concepts;
            Hashtbl.fold
              (fun p set acc -> (p, sorted_set set) :: acc)
              pages []
            |> List.sort (fun (p1, s1) (p2, s2) ->
                   let c = compare (List.length s2) (List.length s1) in
                   if c <> 0 then c else String.compare p1 p2)
            |> List.filteri (fun i _ -> i < 5)
            |> List.map (fun (p, ks) ->
                   `Assoc
                     [
                       ("path", `String p);
                       ("conceptCount", `Int (List.length ks));
                       ("concepts", `List (List.map (fun k -> `String k) ks));
                     ])
          in
          let concept_json_list =
            List.filteri (fun i _ -> i < 8) concepts |> List.map (fun c -> concept_json ~rank:0 c)
          in
          let edges_json =
            List.map
              (fun (s, t, n, sp, w) ->
                `Assoc
                  [
                    ("sourceKey", `String s);
                    ("targetKey", `String t);
                    ("relation", `String "co_occurs");
                    ("sharedPageCount", `Int n);
                    ("sharedPages", `List (List.filteri (fun k _ -> k < 5) (List.map (fun p -> `String p) sp)));
                    ("weight", `Float w);
                  ])
              comp_edges
          in
          clusters :=
            `Assoc
              [
                ("key", `String label_concept.key);
                ("label", `String label_concept.label);
                ("score", `Float score);
                ("concepts", `List concept_json_list);
                ("pages", `List pages);
                ("edges", `List edges_json);
              ]
            :: !clusters)))
    catalog;
  let getf k j = match Json.member_opt k j with Some (`Float f) -> f | _ -> 0. in
  let gets k j = match Json.member_opt k j with Some (`String s) -> s | _ -> "" in
  let getl k j = match Json.member_opt k j with Some (`List l) -> List.length l | _ -> 0 in
  List.sort
    (fun a b ->
      let c = Float.compare (getf "score" b) (getf "score" a) in
      if c <> 0 then c
      else
        let c = compare (getl "concepts" b) (getl "concepts" a) in
        if c <> 0 then c else String.compare (gets "key" a) (gets "key" b))
    !clusters
  |> List.filteri (fun i _ -> i < 6)

type page_acc = { mutable concept_keys : string list; mutable top_count : int; mutable evidence : float }

let build_entrypoints (catalog : concept list) =
  let top_keys =
    List.filteri (fun i _ -> i < 10) catalog |> List.map (fun c -> c.key)
  in
  let pages : (string, page_acc) Hashtbl.t = Hashtbl.create 32 in
  List.iter
    (fun (c : concept) ->
      let ev_by_path : (string, float) Hashtbl.t = Hashtbl.create 8 in
      List.iter
        (fun e ->
          let cur = match Hashtbl.find_opt ev_by_path e.path with Some x -> x | None -> 0. in
          Hashtbl.replace ev_by_path e.path (cur +. e.score))
        c.evidence;
      List.iter
        (fun path ->
          let p =
            match Hashtbl.find_opt pages path with
            | Some p -> p
            | None ->
                let p = { concept_keys = []; top_count = 0; evidence = 0. } in
                Hashtbl.replace pages path p;
                p
          in
          if not (List.mem c.key p.concept_keys) then (
            p.concept_keys <- c.key :: p.concept_keys;
            if List.mem c.key top_keys then p.top_count <- p.top_count + 1);
          let ev = match Hashtbl.find_opt ev_by_path path with Some x -> x | None -> 0. in
          p.evidence <- p.evidence +. ev)
        (sorted_set c.page_paths))
    catalog;
  Hashtbl.fold
    (fun path p acc ->
      let concepts =
        List.filter_map (fun k -> List.find_opt (fun (c : concept) -> c.key = k) catalog) p.concept_keys
        |> List.sort (fun a b ->
               let c = Float.compare b.score a.score in
               if c <> 0 then c else String.compare a.key b.key)
      in
      let concept_count = List.length concepts in
      let score = round3 (float_of_int (p.top_count * 1000) +. float_of_int (concept_count * 100) +. p.evidence) in
      ( path,
        p.top_count,
        concept_count,
        p.evidence,
        score,
        `Assoc
          [
            ("path", `String path);
            ("score", `Float score);
            ("conceptCount", `Int concept_count);
            ("topConceptCount", `Int p.top_count);
            ("concepts", `List (List.map (fun (c : concept) -> `Assoc [ ("key", `String c.key); ("label", `String c.label) ]) concepts));
            ("evidenceScore", `Float (round3 p.evidence));
          ] )
      :: acc)
    pages []
  |> List.sort (fun (_, t1, c1, e1, _, _) (_, t2, c2, e2, _, _) ->
         let c = compare t2 t1 in
         if c <> 0 then c
         else
           let c = compare c2 c1 in
           if c <> 0 then c
           else
             let c = Float.compare e2 e1 in
             if c <> 0 then c else String.compare "" "")
  |> List.filteri (fun i _ -> i < 5)
  |> List.map (fun (_, _, _, _, _, j) -> j)

let build (input : input) : Store_sig.snapshot =
  let candidates : Store_sig.phrase_candidate list =
    Extractor.apply_df_ceiling ~page_count:input.page_count input.candidates
  in
  let catalog = aggregate candidates in
  (* Small-corpus relaxation: the standard threshold (>= 2 pages and >= 3
     occurrences) leaves the snapshot empty for a small library (a 6-page
     docs tree has no such concept). Below the normal corpus size a concept
     on one page with two occurrences still orients an agent. The threshold
     is a pure function of the page count, so the snapshot stays
     deterministic (K23); at or above the normal size the standard threshold
     applies. *)
  let small_corpus = input.page_count < 20 in
  let sorted_catalog =
    List.filter
      (fun (c : concept) ->
        if small_corpus then
          Hashtbl.length c.page_paths >= 1 && c.occurrences >= 2
        else Hashtbl.length c.page_paths >= 2 && c.occurrences >= 3)
      catalog
    |> List.sort compare_concepts
  in
  let canonical =
    List.map (fun t -> normalize_key (String.lowercase_ascii t)) input.glossary
    |> List.filter (fun k -> k <> "")
  in
  let catalog_json =
    List.mapi
      (fun i (c : concept) ->
        let j = concept_json ~rank:(i + 1) c in
        if List.mem c.key canonical then
          match j with `Assoc fields -> `Assoc (fields @ [ ("canonical", `Bool true) ]) | other -> other
        else j)
      sorted_catalog
  in
  let top_concepts = List.filteri (fun i _ -> i < 10) catalog_json in
  let cmap = concept_map sorted_catalog in
  let clusters = build_clusters sorted_catalog in
  let entrypoints = build_entrypoints sorted_catalog in
  {
    Store_sig.extractor_version = input.extractor_version;
    config_hash = input.config_hash;
    content_revision = (match input.content_revision with Some r -> Some r | None -> Some (content_revision input.candidates));
    status = "ready";
    catalog = `List catalog_json;
    top_concepts = `List top_concepts;
    concept_map = cmap;
    clusters = `List clusters;
    entrypoints = `List entrypoints;
  }
