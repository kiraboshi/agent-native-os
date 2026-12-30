(* Tests for Content_address: known vector, sections, library root, wording. *)

open Agentkb

let known_vector () =
  (* sha256("") = e3b0c442... *)
  let empty = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855" in
  Alcotest.(check string) "empty digest" empty (Content_address.digest_bytes "");
  Alcotest.(check string) "empty address" ("sha256:" ^ empty) (Content_address.of_bytes "");
  Alcotest.(check string) "abc digest"
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    (Content_address.digest_bytes "abc");
  Alcotest.(check bool) "valid" true (Content_address.is_valid ("sha256:" ^ empty));
  Alcotest.(check bool) "uppercase invalid" false (Content_address.is_valid ("sha256:" ^ String.uppercase_ascii empty))

let sections () =
  let page = "# Title\n\nintro\n\n## Alpha\n\nhello\n\n### Nested\n\nx\n\n## Beta\n\nworld\n" in
  let secs = Content_address.markdown_sections page in
  let anchors = List.map (fun (s : Content_address.section) -> s.anchor) secs in
  Alcotest.(check (list string)) "anchors" [ "title"; "alpha"; "nested"; "beta" ] anchors;
  let alpha = Option.get (Content_address.section_content page "alpha") in
  Alcotest.(check bool) "alpha includes nested" true (String.length alpha > 0);
  (* editing outside a section leaves its address stable *)
  let a1 = Content_address.section_address page "beta" in
  let page2 = String.concat "\n" [ "# Title"; ""; "intro changed"; ""; "## Alpha"; ""; "hello changed"; ""; "### Nested"; ""; "x"; ""; "## Beta"; ""; "world"; "" ] in
  let a2 = Content_address.section_address page2 "beta" in
  Alcotest.(check (option string)) "beta stable" a1 a2;
  (* duplicate anchors get -1, -2 *)
  let dup = "## Same\n\na\n\n## Same\n\nb\n" in
  let anchors2 = List.map (fun (s : Content_address.section) -> s.anchor) (Content_address.markdown_sections dup) in
  Alcotest.(check (list string)) "dedupe" [ "same"; "same-1" ] anchors2

let library_root_order () =
  let a = "sha256:" ^ Content_address.digest_bytes "a" in
  let b = "sha256:" ^ Content_address.digest_bytes "b" in
  let r1 = Content_address.library_root [ ("b.md", b); ("a.md", a) ] in
  let r2 = Content_address.library_root [ ("a.md", a); ("b.md", b) ] in
  Alcotest.(check string) "order independent" r1 r2;
  let expected = Content_address.of_bytes (Printf.sprintf "a.md\t%s\nb.md\t%s\n" a b) in
  Alcotest.(check string) "merkle root" expected r1

let wording () =
  let cited = "sha256:" ^ Content_address.digest_bytes "old" in
  let current = "sha256:" ^ Content_address.digest_bytes "new" in
  let m = Content_address.superseded_message "plan:x" cited (Some current) in
  Alcotest.(check string) "superseded wording"
    (Printf.sprintf "superseded: plan:x now holds other content (cited ~%s; current is ~%s). Read the current version or the cited one from history." cited current)
    m;
  let u = Content_address.superseded_message "plan:x" cited None in
  Alcotest.(check string) "unavailable wording"
    (Printf.sprintf "unavailable: plan:x no longer has the cited content ~%s." cited)
    u;
  (* pin before anchor *)
  let pinned = Content_address.with_content_address "agentos://knowledge/kb/pages/a.md#sec" (Some cited) in
  Alcotest.(check string) "pin before anchor" ("agentos://knowledge/kb/pages/a.md~" ^ cited ^ "#sec") pinned;
  let bare, pin = Content_address.without_content_address pinned in
  Alcotest.(check string) "unpin" "agentos://knowledge/kb/pages/a.md#sec" bare;
  Alcotest.(check (option string)) "pin value" (Some cited) pin

let () =
  Alcotest.run "core_content"
    [
      ("content_address",
       [
         Alcotest.test_case "known vector" `Quick known_vector;
         Alcotest.test_case "sections" `Quick sections;
         Alcotest.test_case "library root order" `Quick library_root_order;
         Alcotest.test_case "superseded wording" `Quick wording;
       ]);
    ]
