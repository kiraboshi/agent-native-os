(* Tests for Ref_parse: grammar, roundtrip property, path normalisation. *)

open Agentkb

let hex64 =
  "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

let pin = "~sha256:" ^ hex64

let check_parse_ok input = function
  | Ok v -> v
  | Error e -> Alcotest.failf "parse %S failed: %s" input (Err.code_name e.Err.code)

let spec_forms () =
  (* short knowledge ref *)
  let r = check_parse_ok "plans/project-library.md" (Ref_parse.parse "decodex:plans/project-library.md") in
  (match r with
  | Ref k ->
      Alcotest.(check string) "kb" "decodex" k.Ref_parse.knowledge_base;
      Alcotest.(check string) "path" "plans/project-library.md" k.Ref_parse.path
  | _ -> Alcotest.fail "expected Ref");
  (* URI forms *)
  let u = check_parse_ok "decodex://knowledge/decodex/pages/plans/a.md#design" (Ref_parse.parse "decodex://knowledge/decodex/pages/plans/a.md#design") in
  (match u with
  | Ref k ->
      Alcotest.(check string) "anchor" "design" (Option.get k.Ref_parse.anchor);
      Alcotest.(check string) "uri prints agentos" "agentos://knowledge/decodex/pages/plans/a.md#design" (Ref_parse.print u)
  | _ -> Alcotest.fail "expected Ref");
  (* content pin before anchor *)
  let p = check_parse_ok "x" (Ref_parse.parse ("decodex://knowledge/decodex/pages/a.md" ^ pin ^ "#sec")) in
  (match p with
  | Ref k ->
      Alcotest.(check (option string)) "content" (Some ("sha256:" ^ hex64)) k.Ref_parse.content;
      Alcotest.(check (option string)) "anchor" (Some "sec") k.Ref_parse.anchor;
      Alcotest.(check string) "print" ("agentos://knowledge/decodex/pages/a.md" ^ pin ^ "#sec") (Ref_parse.print p)
  | _ -> Alcotest.fail "expected Ref");
  (* memory turn URI, both schemes *)
  let m = check_parse_ok "x" (Ref_parse.parse "decodex://memory/foo-sessions/threads/abc-1/turn-3") in
  (match m with
  | Memory_turn t ->
      Alcotest.(check string) "base" "foo-sessions" t.Ref_parse.base;
      Alcotest.(check int) "turn" 3 t.Ref_parse.turn;
      Alcotest.(check string) "print" "agentos://memory/foo-sessions/threads/abc-1/turn-3" (Ref_parse.print m)
  | _ -> Alcotest.fail "expected Memory_turn");
  let m2 = check_parse_ok ("agentos://memory/foo/threads/t/turn-1" ^ pin) (Ref_parse.parse ("agentos://memory/foo/threads/t/turn-1" ^ pin)) in
  (match m2 with Memory_turn t -> Alcotest.(check (option string)) "turn pin" (Some ("sha256:" ^ hex64)) t.Ref_parse.content | _ -> Alcotest.fail "expected turn");
  (* a turn fragment form is refused *)
  (match Ref_parse.parse "decodex://memory/foo/threads/t#turn-1" with
  | Error e -> Alcotest.(check string) "turn fragment refused" "bad_ref" (Err.code_name e.Err.code)
  | Ok _ -> Alcotest.fail "expected bad_ref for a turn fragment");
  (* thread handle *)
  (match check_parse_ok "x" (Ref_parse.parse "thread:abc#turn-2") with
  | Thread t ->
      Alcotest.(check string) "thread id" "abc" t.Ref_parse.thread_id;
      Alcotest.(check (option int)) "turn" (Some 2) t.Ref_parse.turn
  | _ -> Alcotest.fail "expected Thread");
  (* requirement *)
  (match check_parse_ok "x" (Ref_parse.parse "FR-KG16") with
  | Requirement r -> Alcotest.(check string) "req" "FR-KG16" r.Ref_parse.req_id
  | _ -> Alcotest.fail "expected Requirement");
  (match check_parse_ok "x" (Ref_parse.parse "INV-K3") with
  | Requirement r -> Alcotest.(check string) "req" "INV-K3" r.Ref_parse.req_id
  | _ -> Alcotest.fail "expected Requirement");
  (* handle with revision *)
  (match check_parse_ok "x" (Ref_parse.parse "plan:project-library@abc123#design") with
  | Handle (k, id, rev, anchor, _) ->
      Alcotest.(check string) "kind" "plan" (Ref_parse.string_of_kind k);
      Alcotest.(check string) "id" "project-library" id;
      Alcotest.(check (option string)) "rev" (Some "abc123") rev;
      Alcotest.(check (option string)) "anchor" (Some "design") anchor
  | _ -> Alcotest.fail "expected Handle");
  (* kb@remote *)
  (match check_parse_ok "x" (Ref_parse.parse "docs@remote:guide.md") with
  | Ref k ->
      Alcotest.(check string) "kb" "docs" k.Ref_parse.knowledge_base;
      Alcotest.(check (option string)) "remote" (Some "remote") k.Ref_parse.remote
  | _ -> Alcotest.fail "expected Ref");
  (* arboretum scheme *)
  (match check_parse_ok "x" (Ref_parse.parse "arboretum://knowledge/other/pages/a.md") with
  | Ref k -> Alcotest.(check string) "scheme" "arboretum" (Ref_parse.string_of_scheme k.Ref_parse.scheme)
  | _ -> Alcotest.fail "expected Ref");
  ()

let path_normalisation () =
  (match Ref_parse.normalize_path "/a/b.md/" with
  | Ok v -> Alcotest.(check string) "trim slashes" "a/b.md" v
  | Error e -> Alcotest.failf "normalize_path: %s" (Err.code_name e.Err.code));
  let bad p =
    match Ref_parse.normalize_path p with
    | Ok v -> Alcotest.failf "expected reject %S, got %S" p v
    | Error _ -> ()
  in
  List.iter bad [ ""; "a\\b.md"; "a//b.md"; "./a.md"; "a/../b.md"; "a/./b.md" ]

let roundtrip_property () =
  let open QCheck2 in
  let path_gen =
    let open Gen in
    let seg =
      let* n = int_range 1 12 in
      let* i = int_range 0 61 in
      let chars = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789" in
      pure (String.make n chars.[i])
    in
    map (String.concat "/") (list_size (int_range 1 4) seg)
  in
  let ref_gen =
    let open Gen in
    let* kb = pure "docs" in
    let* path = path_gen in
    let* anchor = oneof_weighted [ (1, pure None); (2, map (fun a -> Some a) (pure "intro")) ] in
    let* pin = oneof_weighted [ (1, pure None); (2, map (fun h -> Some ("sha256:" ^ h)) (pure hex64)) ] in
    pure (Ref_parse.Ref { Ref_parse.scheme = Ref_parse.Agentos; knowledge_base = kb; remote = None; path; anchor; content = pin })
  in
  let prop =
    Test.make ~name:"parse (print r) = Ok r" ~count:200 ~print:(fun r -> Ref_parse.print r) ref_gen
      (fun r ->
        match Ref_parse.parse (Ref_parse.print r) with
        | Ok r' -> r' = r
        | Error _ -> false)
  in
  QCheck_alcotest.to_alcotest prop

let () =
  Alcotest.run "core_ref"
    [
      ("ref_parse", [ Alcotest.test_case "spec forms" `Quick spec_forms; Alcotest.test_case "path normalisation" `Quick path_normalisation; roundtrip_property () ]);
    ]
