(* Tests for Extractor (rake-v2) and Discovery snapshot. *)

open Agentkb

let content =
  "# Knowledge Graphs\n\nKnowledge graphs connect knowledge graphs to concepts. Knowledge graphs make knowledge graphs useful.\n\n## Notes\n\nKnowledge graphs appear on many pages. Knowledge graphs repeat.\n"

let determinism () =
  let g = [ "knowledge graph" ] in
  let a = Extractor.extract_page ~extractor:Extractor.rake_v2 ~glossary:g ~path:"a.md" ~content_hash:"h1" ~content in
  let b = Extractor.extract_page ~extractor:Extractor.rake_v2 ~glossary:g ~path:"a.md" ~content_hash:"h1" ~content in
  Alcotest.(check bool) "deterministic" true (a = b);
  Alcotest.(check bool) "has candidates" true (a <> []);
  (* structure weighting: a key from the title is weighted x1.5 *)
  let keys = Extractor.structure_keys content in
  Alcotest.(check bool) "structure has knowledge graph" true (List.mem "knowledge graph" keys);
  (* versions *)
  Alcotest.(check string) "rake-v2 version" "rake-v2" Extractor.rake_v2.version;
  Alcotest.(check string) "memory version" "rake-v2-memory" Extractor.rake_v2_memory.version;
  Alcotest.(check bool) "config hashes differ" true (Extractor.rake_v2.config_hash <> Extractor.rake_v2_memory.config_hash);
  (* phrase cap *)
  Alcotest.(check int) "short cap" 30 (Extractor.phrase_cap "one two three")

let snapshot () =
  let cand path key score freq =
    Store_sig.
      {
        path;
        content_hash = "h-" ^ path;
        extractor_version = "rake-v2";
        phrase = key;
        normalized_phrase = key;
        concept_key = key;
        score;
        frequency = freq;
        word_count = 2;
      }
  in
  let candidates =
    [ cand "a.md" "knowledge graph" 9.0 2; cand "b.md" "knowledge graph" 8.0 2;
      cand "a.md" "memory base" 1.0 1; cand "b.md" "memory base" 1.0 1;
      cand "c.md" "memory base" 1.0 1 ]
  in
  let snap =
    Discovery.build
      {
        Discovery.extractor_version = "rake-v2";
          config_hash = "cfg";
          content_revision = None;
          page_count = 3;
          glossary = [ "knowledge graph" ];
          candidates;
        }
  in
  let catalog = match snap.Store_sig.catalog with `List l -> l | _ -> [] in
  Alcotest.(check int) "two concepts" 2 (List.length catalog);
  let kg = List.hd catalog in
  Alcotest.(check string) "top concept key" "knowledge graph" (Option.get (Json.string_opt "key" kg));
  Alcotest.(check (option bool)) "canonical" (Some true) (Json.bool_opt "canonical" kg);
  (* concept map has an edge between the two concepts sharing 2 pages *)
  let edges = match Json.member_opt "edges" snap.Store_sig.concept_map with Some (`List l) -> l | _ -> [] in
  Alcotest.(check int) "one co-occurrence edge" 1 (List.length edges);
  (* clusters: the two concepts form one component *)
  let clusters = match snap.Store_sig.clusters with `List l -> l | _ -> [] in
  Alcotest.(check int) "one cluster" 1 (List.length clusters);
  (* entrypoints: a.md has both top concepts *)
  let eps = match snap.Store_sig.entrypoints with `List l -> l | _ -> [] in
  Alcotest.(check bool) "has entrypoints" true (eps <> []);
  (* config hash deterministic and glossary-sensitive *)
  let h1 = Discovery.config_hash ~extractor_version:"rake-v2" ~glossary:[ "a"; "b" ] in
  let h2 = Discovery.config_hash ~extractor_version:"rake-v2" ~glossary:[ "b"; "a" ] in
  let h3 = Discovery.config_hash ~extractor_version:"rake-v2" ~glossary:[ "a" ] in
  Alcotest.(check string) "glossary order independent" h1 h2;
  Alcotest.(check bool) "glossary changes hash" true (h1 <> h3)

(* Small-corpus relaxation: a single-page concept with two occurrences is
   admitted when the corpus is small, so an agent still gets orientation from
   a docs tree that has no shared concepts; the same concept is dropped once
   the corpus reaches the normal size. *)
let small_corpus_threshold () =
  let cand path key score freq =
    Store_sig.
      { path; content_hash = "h-" ^ path; extractor_version = "rake-v2"; phrase = key;
        normalized_phrase = key; concept_key = key; score; frequency = freq; word_count = 2 }
  in
  let candidates = [ cand "a.md" "nix ocaml env" 3.0 2 ] in
  let build page_count =
    Discovery.build
      { Discovery.extractor_version = "rake-v2"; config_hash = "cfg"; content_revision = None;
        page_count; glossary = []; candidates }
  in
  let catalog n = match (build n).Store_sig.catalog with `List l -> l | _ -> [] in
  Alcotest.(check int) "small corpus admits a one-page concept" 1 (List.length (catalog 3));
  Alcotest.(check int) "normal corpus drops it" 0 (List.length (catalog 30))

let () =
  Alcotest.run "core_discovery"
    [
      ("extractor", [ Alcotest.test_case "determinism and structure" `Quick determinism ]);
      ("discovery", [ Alcotest.test_case "snapshot" `Quick snapshot; Alcotest.test_case "small-corpus threshold" `Quick small_corpus_threshold ]);
    ]
