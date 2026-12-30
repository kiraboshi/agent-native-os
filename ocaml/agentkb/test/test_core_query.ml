(* Tests for Query: parse, filler, ladder, matches. *)

open Agentkb

let parse_ok input =
  match Query.parse input with
  | Ok q -> q
  | Error e -> Alcotest.failf "parse %S failed: %s" input (Err.code_name e.Err.code)

let parsing () =
  let q = parse_ok "how long is \"session memory\" retained path:plans/ type:plan kb:docs" in
  Alcotest.(check (list string)) "phrases" [ "session memory" ] q.Query.phrases;
  Alcotest.(check int) "three filters" 3 (List.length q.Query.filters);
  Alcotest.(check (list string)) "terms" [ "how"; "long"; "is"; "retained" ] q.Query.terms;
  (* unknown prefix is a term; url stays a term *)
  let q2 = parse_ok "C++: foo http://x/y thread:abc" in
  Alcotest.(check bool) "unknown prefix term" true (List.mem "C++:" q2.Query.terms);
  Alcotest.(check bool) "url term" true (List.mem "http://x/y" q2.Query.terms);
  (* unbalanced quote -> query_syntax *)
  (match Query.parse "\"unbalanced" with
  | Error e -> Alcotest.(check string) "unbalanced" "query_syntax" (Err.code_name e.Err.code)
  | Ok _ -> Alcotest.fail "expected query_syntax");
  (* empty filter value -> query_syntax *)
  (match Query.parse "path:" with
  | Error e -> Alcotest.(check string) "empty filter" "query_syntax" (Err.code_name e.Err.code)
  | Ok _ -> Alcotest.fail "expected query_syntax")

let filler () =
  Alcotest.(check string) "strip filler" "long session memory retained" (Query.strip_filler "how long is session memory retained");
  (* all filler kept as-is *)
  Alcotest.(check string) "all filler" "the of" (Query.strip_filler "the of");
  (* identifiers untouched *)
  Alcotest.(check string) "identifier" "stripBm25QueryFiller" (Query.strip_filler "stripBm25QueryFiller");
  (* longest terms only when > 3 tokens *)
  let l = Query.longest_terms "how long is session memory retained" in
  Alcotest.(check int) "three terms" 3 (List.length l);
  Alcotest.(check string) "longest" "retained" (List.hd l);
  Alcotest.(check (list string)) "short query no ladder" [] (Query.longest_terms "session memory");
  let ladder = Query.ladder "how long is session memory retained" in
  Alcotest.(check int) "ladder length" 2 (List.length ladder)

let matches_test () =
  let content = "line one about alpha\nline two beta\nline three alpha beta\nline four\nalpha five" in
  let ms = Query.matches ~content ~query:"alpha beta" in
  Alcotest.(check int) "at most 3" 3 (List.length ms);
  Alcotest.(check string) "first match" "line one about alpha" (List.hd ms);
  (* long line cut to 240 *)
  let long = String.make 300 'x' ^ " token" in
  let ms2 = Query.matches ~content:long ~query:"token" in
  Alcotest.(check int) "cut to 240" 240 (String.length (List.hd ms2));
  (* no match -> first 240 chars of the content *)
  let ms3 = Query.matches ~content:content ~query:"zzz" in
  Alcotest.(check string) "fallback" content (List.hd ms3);
  (* single-char tokens ignored *)
  Alcotest.(check int) "one char ignored" 1 (List.length (Query.matches ~content:"a b c" ~query:"a"))

let () =
  Alcotest.run "core_query"
    [
      ("query",
       [
         Alcotest.test_case "parse" `Quick parsing;
         Alcotest.test_case "filler" `Quick filler;
         Alcotest.test_case "matches" `Quick matches_test;
       ]);
    ]
