(* Reducer tests: turn opening, brackets, joining, automated turns, bounds,
   fit_response, redaction ordering, 400-turn slicing, turn docs. *)

open Agentkb
module S = Harness_sig
module R = Reducer

let header ?parent ?cwd ?(hint = None) id =
  {
    S.thread_id = id;
    parent_thread_id = parent;
    cwd;
    started_at = Some "2026-01-01T00:00:00Z";
    origin_hint = hint;
    title = None;
    excluded = None;
  }

let user ?(injected = false) text = S.User { at = Some "t1"; text; injected }

let assistant ?model ?provider ?id text =
  S.Assistant { at = Some "t2"; text; model; provider; message_id = id }

let reduce ?(origin = S.Interactive) ?(limits = R.default_limits) events =
  R.reduce ~engine:S.Dsh ~origin ~transcript:"dsh:/x" ~limits (List.to_seq events)

(* A trivial redactor used to prove redaction runs before bounding. *)
let fake_redactor (s : string) : string * (string * int) list =
  let needle = "SECRET" in
  let n = String.length needle in
  let buf = Buffer.create (String.length s) in
  let count = ref 0 in
  let i = ref 0 in
  while !i < String.length s do
    if !i + n <= String.length s && String.sub s !i n = needle then (
      incr count;
      Buffer.add_string buf "[redacted:test]";
      i := !i + n)
    else (
      Buffer.add_char buf s.[!i];
      incr i)
  done;
  (Buffer.contents buf, if !count > 0 then [ ("test", !count) ] else [])

let test_human_opens () =
  let turns =
    reduce [ S.Header (header ~cwd:"/p" "th"); user "first ask"; assistant ~model:"m" ~provider:"p" "first answer"; user "second ask"; assistant "second answer" ]
  in
  Alcotest.(check int) "two turns" 2 (List.length turns);
  let t1 = List.nth turns 0 and t2 = List.nth turns 1 in
  Alcotest.(check string) "request" "first ask" t1.request;
  Alcotest.(check string) "response" "first answer" t1.response;
  Alcotest.(check (option string)) "model" (Some "m") t1.model;
  Alcotest.(check (option string)) "provider" (Some "p") t1.provider;
  Alcotest.(check string) "title" "first ask" t1.title;
  Alcotest.(check string) "second request" "second ask" t2.request;
  Alcotest.(check int) "index 2" 2 t2.index

let test_injected_ignored () =
  let turns = reduce [ S.Header (header "th"); user ~injected:true "context"; user "real"; assistant "ok" ] in
  Alcotest.(check int) "one turn" 1 (List.length turns);
  Alcotest.(check string) "request is the human one" "real" (List.nth turns 0).request

let test_empty_request_dropped () =
  let turns = reduce [ S.Header (header "th"); assistant "orphan"; user "   "; user "q"; assistant "a" ] in
  Alcotest.(check int) "only the turn with a request" 1 (List.length turns);
  Alcotest.(check string) "request" "q" (List.nth turns 0).request;
  Alcotest.(check string) "response" "a" (List.nth turns 0).response

let test_bracket_turn () =
  let turns =
    reduce
      [
        S.Header (header "th");
        S.Turn_start { at = Some "s1" };
        user "bracketed";
        assistant "part one";
        assistant "part two";
        S.Turn_end { at = Some "e1"; final = Some "the final report" };
        S.Turn_start { at = Some "s2" };
        S.Turn_end { at = Some "e2"; final = Some "no human message" };
      ]
  in
  Alcotest.(check int) "one turn (the empty bracket is dropped)" 1 (List.length turns);
  let t = List.nth turns 0 in
  (* the explicit final replaces the last assistant text; earlier commentary stays *)
  Alcotest.(check string) "final report overrides the last assistant text" "part one\n\nthe final report" t.response;
  Alcotest.(check (option string)) "started" (Some "s1") t.started_at;
  Alcotest.(check (option string)) "completed" (Some "e1") t.completed_at

let test_assistant_join () =
  let turns =
    reduce [ S.Header (header "th"); user "q"; assistant ~id:"m1" "Hel"; assistant ~id:"m1" "lo"; assistant ~id:"m2" "second" ]
  in
  let t = List.nth turns 0 in
  Alcotest.(check string) "chunks of one message join, messages join with a blank line" "Hello\n\nsecond" t.response

let test_automated () =
  let events = [ S.Header (header "th"); user "do it"; assistant "commentary"; assistant "report"; S.Turn_end { at = None; final = Some "the report" } ] in
  let t = List.hd (reduce ~origin:S.Subagent events) in
  Alcotest.(check string) "request kept" "do it" t.request;
  Alcotest.(check string) "only the final report" "the report" t.response;
  let t2 = List.hd (reduce ~origin:S.Interactive events) in
  Alcotest.(check string) "interactive keeps commentary" "commentary\n\nthe report" t2.response;
  let t3 = List.hd (reduce ~origin:S.Automated [ S.Header (header "th"); user "x"; assistant "c1"; assistant "c2" ]) in
  Alcotest.(check string) "no final: last assistant text only" "c2" t3.response

let test_request_bound () =
  let big = String.make (R.default_limits.request_bytes + 500) 'a' in
  let t = List.hd (reduce [ S.Header (header "th"); user big; assistant "ok" ]) in
  let suffix = Printf.sprintf "\n…[truncated %d bytes]" 500 in
  Alcotest.(check int) "request bytes" (R.default_limits.request_bytes + String.length suffix) (String.length t.request);
  Alcotest.(check bool) "marker" true (Filename.check_suffix t.request suffix)

let test_fit_response () =
  let max = R.default_limits.response_bytes in
  let small = R.fit_response "c" "f" max in
  Alcotest.(check string) "fits whole" "c\n\nf" small;
  let final_ = String.make 3000 'f' in
  let commentary = String.make 20000 'c' in
  let r = R.fit_response commentary final_ max in
  Alcotest.(check bool) "fits" true (String.length r <= max);
  Alcotest.(check bool) "final kept whole at the end" true (Filename.check_suffix r final_);
  Alcotest.(check bool) "commentary cut first" true (String.length r > String.length final_ && String.length r - String.length final_ > 256);
  let huge_final = String.make (max + 1000) 'F' in
  let r2 = R.fit_response commentary huge_final max in
  let contains needle hay =
    let n = String.length needle in
    let rec go i = i + n <= String.length hay && (String.sub hay i n = needle || go (i + 1)) in
    go 0
  in
  (* a final longer than the bound takes the whole budget: no commentary *)
  Alcotest.(check bool) "commentary dropped when the final fills the bound" false
    (contains (String.make 30 'c') r2);
  Alcotest.(check bool) "final bounded (marker appended)" true
    (String.length r2 <= max + 40 && contains (String.make 30 'F') r2);
  let r3 = R.fit_response commentary (String.make 9000 'F') max in
  Alcotest.(check bool) "short final leaves room for cut commentary" true
    (contains "…[truncated " r3 && String.length r3 <= max && contains (String.make 9000 'F') r3);
  (* room = max - kept - 64; a final at 10,300 bytes leaves room below the 256 floor *)
  let short_room = R.fit_response "commentary" (String.make 10300 'x') max in
  Alcotest.(check bool) "no room above 256 bytes: final only" true
    (not (contains "commentary" short_room) && contains (String.make 100 'x') short_room)

let contains hay needle =
  let n = String.length needle in
  let rec go i = i + n <= String.length hay && (String.sub hay i n = needle || go (i + 1)) in
  n = 0 || go 0

let test_redaction_before_bounding () =
  R.set_redactor fake_redactor;
  Fun.protect
    ~finally:(fun () -> R.set_redactor (fun s -> (s, [])))
    (fun () ->
      (* 6,000 bytes of SECRET expand under redaction; the bound applies after *)
      let req = String.concat "" (List.init 1000 (fun _ -> "SECRET ")) in
      let t = List.hd (reduce [ S.Header (header "th"); user req; assistant "SECRET" ]) in
      Alcotest.(check bool) "no secret survives" false (contains t.request "SECRET");
      Alcotest.(check bool) "redacted marker" true (contains t.request "[redacted:test]");
      Alcotest.(check (option int)) "request and response counts merged" (Some 1001) (List.assoc_opt "test" t.redactions);
      Alcotest.(check bool) "request bounded after redaction" true (String.length t.request <= R.default_limits.request_bytes + 40);
      Alcotest.(check bool) "truncation marker" true (contains t.request "…[truncated "))

let test_400_turns () =
  let events = ref [ S.Header (header "th") ] in
  for i = 1 to 450 do
    events := !events @ [ user (Printf.sprintf "q%d" i); assistant (Printf.sprintf "a%d" i) ]
  done;
  let turns = reduce !events in
  Alcotest.(check int) "400 most recent" 400 (List.length turns);
  Alcotest.(check string) "first kept is q51" "q51" (List.hd turns).request;
  Alcotest.(check int) "re-indexed from 1" 1 (List.hd turns).index;
  Alcotest.(check int) "last index 400" 400 (List.nth turns 399).index;
  Alcotest.(check string) "last is q450" "q450" (List.nth turns 399).request

let test_turn_doc () =
  let turns = reduce [ S.Header (header ~cwd:"/p" "th-1"); user "line one\nline two"; assistant "answer" ] in
  let doc = R.turn_doc ~transcript:"dsh:/x" (List.hd turns) in
  Alcotest.(check string) "path" "threads/th-1/turn-1" doc.Store_sig.path;
  Alcotest.(check string) "title = first request line" "line one" doc.title;
  Alcotest.(check string) "content" "## Request\n\nline one\nline two\n\n## Response\n\nanswer\n" doc.content;
  Alcotest.(check string) "hash" ("sha256:" ^ Digestif.SHA256.(to_hex (digest_string doc.content))) doc.content_hash;
  let m = doc.metadata in
  Alcotest.(check (option string)) "threadId" (Some "th-1") (Json.string_opt "threadId" m);
  Alcotest.(check (option int)) "index" (Some 1) (Json.int_opt "index" m);
  Alcotest.(check (option string)) "engine" (Some "dsh") (Json.string_opt "engine" m);
  Alcotest.(check (option string)) "origin" (Some "interactive") (Json.string_opt "origin" m);
  Alcotest.(check (option string)) "cwd" (Some "/p") (Json.string_opt "cwd" m);
  Alcotest.(check bool) "redactions object" true (match Json.member_opt "redactions" m with Some (`Assoc _) -> true | _ -> false);
  Alcotest.(check bool) "parentThreadId key present" true (Json.member_opt "parentThreadId" m <> None)

let test_title_cut () =
  let long = String.concat "" (List.init 200 (fun _ -> "é")) in
  let t = List.hd (reduce [ S.Header (header "th"); user ("\n\n  " ^ long); assistant "a" ]) in
  Alcotest.(check int) "120 characters (code points)" 240 (String.length t.title);
  Alcotest.(check string) "first non-empty line" "hello world" (R.title_of_request "\n\n  hello world\nsecond")

let test_model_event () =
  let turns =
    reduce [ S.Header (header "th"); S.Model { model = Some "m1"; provider = Some "p1" }; user "q"; assistant "a"; S.Model { model = Some "m2"; provider = None } ]
  in
  (* the Model event before the turn supplies the model; a later Model event
     with no open turn does not overwrite it *)
  Alcotest.(check (option string)) "model from Model event" (Some "m1") (List.hd turns).model;
  let turns2 =
    reduce [ S.Header (header "th"); S.Model { model = Some "m1"; provider = Some "p1" }; S.Model { model = Some "m2"; provider = None }; user "q"; assistant "a" ]
  in
  Alcotest.(check (option string)) "a later Model event applies to turns opened after it" (Some "m2") (List.hd turns2).model;
  Alcotest.(check (option string)) "provider kept" (Some "p1") (List.hd turns2).provider

let () =
  Alcotest.run "ingest_reducer"
    [
      ( "reducer",
        [
          Alcotest.test_case "human user opens a turn" `Quick test_human_opens;
          Alcotest.test_case "injected user text is ignored" `Quick test_injected_ignored;
          Alcotest.test_case "empty-request turns dropped" `Quick test_empty_request_dropped;
          Alcotest.test_case "turn brackets" `Quick test_bracket_turn;
          Alcotest.test_case "assistant chunks join by message id" `Quick test_assistant_join;
          Alcotest.test_case "automated: request + final report" `Quick test_automated;
          Alcotest.test_case "request bound" `Quick test_request_bound;
          Alcotest.test_case "fit_response" `Quick test_fit_response;
          Alcotest.test_case "redaction before bounding" `Quick test_redaction_before_bounding;
          Alcotest.test_case "400 most recent turns" `Quick test_400_turns;
          Alcotest.test_case "turn doc" `Quick test_turn_doc;
          Alcotest.test_case "title" `Quick test_title_cut;
          Alcotest.test_case "model event" `Quick test_model_event;
        ] );
    ]
