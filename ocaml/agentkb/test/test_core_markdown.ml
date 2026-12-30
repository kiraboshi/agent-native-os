(* Tests for Markdown, Okf and Hypertext. *)

open Agentkb

let headings () =
  let doc = "# Project Library\n\nSome *text* with `code`.\n\n## Design Principles\n\nbody\n\n## Design Principles\n\nmore\n\n### Sub\n" in
  let hs = Markdown.headings doc in
  let anchors = List.map (fun (h : Markdown.heading) -> h.anchor) hs in
  Alcotest.(check (list string)) "anchors" [ "project-library"; "design-principles"; "design-principles-1"; "sub" ] anchors;
  let levels = List.map (fun (h : Markdown.heading) -> h.level) hs in
  Alcotest.(check (list int)) "levels" [ 1; 2; 2; 3 ] levels;
  (* line numbers are 1-based *)
  Alcotest.(check int) "first line" 1 (List.hd hs).Markdown.line

let links () =
  let doc =
    "See [other](other.md) and [local](#top) and [web](https://example.com) and [file](./x.png) and [cross](docs:plans/a.md).\n\n```\n[not](link.md)\n```\n"
  in
  let ls = Markdown.links doc in
  let kinds = List.map (fun (l : Markdown.link) -> Markdown.string_of_kind l.kind) ls in
  Alcotest.(check (list string)) "link kinds"
    [ "file_resource"; "same_page_anchor"; "external"; "file_resource"; "cross_kb" ]
    kinds

let okf_frontmatter () =
  let page =
    "---\ntype: plan\ntitle: Project Library\ntags: [kb, graph]\ndepends_on:\n  - decision:0001-x\nlinks:\n  code: [work:W1]\n---\n\nBody with [ref](../decisions/0001-x.md) and [ext](https://e.com).\n\n## Citations\n\n[c](doc:foo)\n"
  in
  match (Okf.parse ~path:"plans/project-library.md" ~content:page).Okf.concept with
  | None -> Alcotest.fail "expected concept"
  | Some c ->
      Alcotest.(check string) "type" "plan" c.Okf.type_;
      Alcotest.(check string) "title" "Project Library" c.Okf.title;
      Alcotest.(check (list string)) "tags" [ "kb"; "graph" ] c.Okf.tags;
      let types = List.map (fun (e : Okf.edge) -> Okf.string_of_edge_type e.edge_type) c.Okf.edges in
      Alcotest.(check bool) "has depends_on" true (List.mem "depends_on" types);
      Alcotest.(check bool) "has library_link" true (List.mem "library_link" types);
      Alcotest.(check bool) "has markdown_link" true (List.mem "markdown_link" types);
      Alcotest.(check bool) "has citation" true (List.mem "citation" types);
      (* markdown link target resolved *)
      let md = List.find (fun (e : Okf.edge) -> e.Okf.edge_type = Okf.Markdown_link) c.Okf.edges in
      Alcotest.(check (option string)) "link target path" (Some "decisions/0001-x.md") md.Okf.target_path;
      (* index.md is not a concept *)
      Alcotest.(check bool) "index not concept" false (Okf.is_concept_path "plans/index.md");
      (* no frontmatter -> no concept *)
      Alcotest.(check bool) "no frontmatter" true ((Okf.parse ~path:"plans/a.md" ~content:"# x\n").Okf.concept = None)

let hypertext () =
  let inputs =
    [
      Hypertext.{ path = "index.md"; content = "# Home\n\nSee [guide](guide.md#setup) and [missing](nope.md).\n" };
      Hypertext.{ path = "guide.md"; content = "# Guide\n\n## Setup\n\nBack to [home](index.md).\n" };
    ]
  in
  let docs, links, unresolved = Hypertext.build ~knowledge_base:"kb" inputs in
  Alcotest.(check int) "two docs" 2 (List.length docs);
  let guide_doc = List.find (fun (d : Hypertext.doc) -> d.path = "guide.md") docs in
  Alcotest.(check (option string)) "title" (Some "Guide") guide_doc.Hypertext.title;
  Alcotest.(check int) "heading count" 2 guide_doc.Hypertext.heading_count;
  (* link to guide.md#setup resolved *)
  let l = List.find (fun (l : Hypertext.link) -> l.target = "guide.md#setup") links in
  Alcotest.(check bool) "resolved exists" true l.resolved_exists;
  Alcotest.(check bool) "anchor exists" true l.resolved_anchor_exists;
  Alcotest.(check (option string)) "target path" (Some "guide.md") l.target_path;
  (* unresolved link to nope.md *)
  let u = List.find (fun (l : Hypertext.link) -> l.target = "nope.md") links in
  Alcotest.(check bool) "missing unresolved" false u.resolved_exists;
  Alcotest.(check bool) "in unresolved" true (List.exists (fun (x : Hypertext.link) -> x.target = "nope.md") unresolved);
  (* backlinks *)
  let back = Hypertext.list_links_to ~knowledge_base:"kb" ~target_path:"guide.md" links in
  Alcotest.(check int) "backlinks to guide" 1 (List.length back);
  Alcotest.(check string) "backlink source" "index.md" (List.hd back).source_path;
  (* entrypoints: guide has inbound 1, outbound 1, headings 2, unresolved 0 -> 5+1.5+2 = 8.5 *)
  let eps = Hypertext.entrypoints ~knowledge_base:"kb" inputs in
  let guide_ep = List.find (fun (e : Hypertext.entrypoint) -> e.path = "guide.md") eps in
  Alcotest.(check (float 0.001)) "guide score" 8.5 guide_ep.score;
  Alcotest.(check string) "top is guide" "guide.md" (List.hd eps).path

let frontmatter_headings () =
  let content =
    "---\ntype: doc\ntitle: Demo\ndescription: x\ntags: [a]\nlinks:\n  guide: [doc:other]\n---\n\n# Demo\n\n## Section\n\nBody.\n"
  in
  let docs = Hypertext.build_documents [ Hypertext.{ path = "demo.md"; content } ] in
  let d = List.hd docs in
  Alcotest.(check (option string)) "title" (Some "Demo") d.Hypertext.title;
  Alcotest.(check int) "headings exclude frontmatter" 2 d.Hypertext.heading_count;
  let hs = Yojson.Safe.Util.to_list d.Hypertext.headings in
  let texts = List.map (fun h -> Yojson.Safe.Util.member "text" h |> Yojson.Safe.Util.to_string) hs in
  Alcotest.(check bool) "no yaml heading" false
    (List.exists (fun t -> String.length t > 4 && String.sub t 0 5 = "type:") texts);
  Alcotest.(check bool) "word count excludes frontmatter" true (d.Hypertext.word_count < 20)

let () =
  Alcotest.run "core_markdown"
    [
      ("markdown", [ Alcotest.test_case "headings" `Quick headings; Alcotest.test_case "links" `Quick links ]);
      ("okf", [ Alcotest.test_case "frontmatter concept and edges" `Quick okf_frontmatter ]);
      ("hypertext", [ Alcotest.test_case "link resolution and backlinks" `Quick hypertext; Alcotest.test_case "frontmatter is not a heading" `Quick frontmatter_headings ]);
    ]
