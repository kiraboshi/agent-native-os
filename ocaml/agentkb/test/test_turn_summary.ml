(* Tests for Turn_summary: deterministic, bounded, extractive summaries. *)

open Agentkb
open Alcotest

let doc request response =
  "## Request\n\n" ^ request ^ "\n\n## Response\n\n" ^ response ^ "\n"

let () =
  run "turn_summary"
    [
      ( "summary",
        [
          ( "gist is the first sentence of request and response", `Quick, fun () ->
              let s = Turn_summary.summarize (doc "Why did we choose X?\n\nMore detail follows." "We chose X because it is fast. Later caveats.") in
              check string "request sentence" "Why did we choose X?" s.request;
              check string "response sentence" "We chose X because it is fast." s.response;
              check string "gist" "Why did we choose X? — We chose X because it is fast." s.gist );
          ( "noise lines are dropped before summarising", `Quick, fun () ->
              let s =
                Turn_summary.summarize
                  (doc "Fix the build" "```\nstack\n```\n    at Foo.bar (x.ml:1)\nThe build was fixed by pinning zlib.")
              in
              check string "response gist" "The build was fixed by pinning zlib." s.response );
          ( "preamble sentences are skipped", `Quick, fun () ->
              let s =
                Turn_summary.summarize
                  (doc "Is the PR ready?"
                     "Let me check the PR state first. The PR is open and green, with two unresolved review threads.")
              in
              check string "substantive sentence" "The PR is open and green, with two unresolved review threads." s.response );
          ( "empty response keeps the request gist", `Quick, fun () ->
              let s = Turn_summary.summarize (doc "Only a request" "") in
              check string "gist" "Only a request" s.gist );
          ( "gist is bounded", `Quick, fun () ->
              let long = String.make 600 'a' in
              let s = Turn_summary.summarize (doc long long) in
              check bool "bounded" true (String.length s.gist <= 222) );
          ( "deterministic and distinctive words", `Quick, fun () ->
              let d = doc "Use agentkb to store turns" "The store keeps contentRef pinned." in
              let a = Turn_summary.summarize d in
              let b = Turn_summary.summarize d in
              check string "same gist" a.gist b.gist;
              check bool "has a distinctive token" true (List.mem "agentkb" a.words) );
          ( "json carries the gist", `Quick, fun () ->
              let j = Turn_summary.summary_to_json (Turn_summary.summarize (doc "Q" "A.")) in
              let gist = Yojson.Safe.Util.(j |> member "gist" |> to_string) in
              check bool "non-empty gist" true (gist <> "") );
        ] );
    ]
