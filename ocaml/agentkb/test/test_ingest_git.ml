(* Git source tests: a throwaway repository created in the test. *)

open Agentkb

let git root args =
  let r = Git_source.run_git ~root ~args ~input:None ~timeout_ms:30000 ~max_bytes:(1 lsl 20) in
  if r.code <> 0 then failwith ("git failed: " ^ String.concat " " args ^ ": " ^ r.stderr);
  r.stdout

let write path content =
  let dir = Filename.dirname path in
  let rec mk d = if Sys.file_exists d then () else (mk (Filename.dirname d); Unix.mkdir d 0o755) in
  mk dir;
  let oc = open_out_bin path in
  output_string oc content;
  close_out oc

let tmpdir () =
  let base = Filename.temp_file "agentkb-git-" "" in
  Sys.remove base;
  Unix.mkdir base 0o755;
  base

let count = ref 0

let make_repo () =
  incr count;
  let root = tmpdir () in
  let run args = ignore (git root args) in
  run [ "init"; "-q"; "-b"; "main" ];
  run [ "config"; "user.email"; "t@example.invalid" ];
  run [ "config"; "user.name"; "Test" ];
  run [ "config"; "commit.gpgsign"; "false" ];
  write (Filename.concat root "docs/guide.md") "# Guide\n\nHello.\n";
  write (Filename.concat root "docs/sub/Plan.MD") "Plan body\n";
  write (Filename.concat root "docs/notes.markdown") "notes\n";
  write (Filename.concat root "docs/image.png") "not markdown";
  write (Filename.concat root "README.md") "# Root readme\n";
  Unix.symlink "guide.md" (Filename.concat root "docs/link.md");
  run [ "add"; "-A" ];
  run [ "commit"; "-q"; "-m"; "one" ];
  root

let git_calls = ref 0

let counting_runner ~root ~args ~input ~timeout_ms ~max_bytes =
  incr git_calls;
  Git_source.run_git ~root ~args ~input ~timeout_ms ~max_bytes

let test_snapshot () =
  let root = make_repo () in
  git_calls := 0;
  match Git_source.snapshot ~run:counting_runner ~root ~ref_:"HEAD" ~path:"docs" () with
  | Error e -> Alcotest.fail (Err.code_name e.Err.code ^ ": " ^ e.message)
  | Ok snap ->
      Alcotest.(check int) "three git invocations" 3 !git_calls;
      Alcotest.(check bool) "complete" true snap.complete;
      let paths = List.map (fun (f : Git_source.file) -> f.path) snap.files in
      Alcotest.(check (list string)) "markdown pages, relative to docs/" [ "guide.md"; "notes.markdown"; "sub/Plan.MD" ] paths;
      let skipped = List.map (fun (s : Git_source.skipped) -> (s.path, s.reason)) snap.skipped in
      Alcotest.(check (list (pair string string))) "symlink skipped by name" [ ("link.md", "symlink") ] skipped;
      let guide = List.find (fun (f : Git_source.file) -> f.path = "guide.md") snap.files in
      Alcotest.(check string) "content" "# Guide\n\nHello.\n" guide.content;
      Alcotest.(check string) "content hash is bare sha256 hex" (Content_address.digest_bytes guide.content) guide.content_hash;
      Alcotest.(check bool) "blob id" true (String.length guide.git_object = 40 || String.length guide.git_object = 64)

let test_default_ref_origin_head () =
  let root = make_repo () in
  ignore (git root [ "update-ref"; "refs/remotes/origin/HEAD"; "refs/heads/main" ]);
  Alcotest.(check string) "origin/HEAD wins" "origin/HEAD" (Git_source.default_ref ~root ());
  match Git_source.resolve_ref ~root None with
  | Ok (r, rev) ->
      Alcotest.(check string) "ref" "origin/HEAD" r;
      Alcotest.(check string) "rev" (String.trim (git root [ "rev-parse"; "HEAD" ])) rev
  | Error e -> Alcotest.fail e.message

let test_default_ref_head () =
  let root = make_repo () in
  Alcotest.(check string) "HEAD fallback" "HEAD" (Git_source.default_ref ~root ());
  match Git_source.resolve_ref ~root None with
  | Ok (r, _) -> Alcotest.(check string) "ref" "HEAD" r
  | Error e -> Alcotest.fail e.message

let test_bad_ref () =
  let root = make_repo () in
  (match Git_source.resolve_revision ~root "--upload-pack=evil" with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "a ref starting with - must be refused");
  match Git_source.resolve_revision ~root "no-such-branch" with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "unknown ref must fail"

let test_bounds () =
  let root = make_repo () in
  (* pages: guide.md 16 B, sub/Plan.MD 10 B, notes.markdown 6 B (link.md is a symlink) *)
  let limits = { Git_source.default_limits with max_file_bytes = 12 } in
  (match Git_source.snapshot ~limits ~root ~ref_:"HEAD" ~path:"docs" () with
  | Error e -> Alcotest.fail e.message
  | Ok snap ->
      Alcotest.(check (list string)) "oversized pages skipped by name"
        [ "notes.markdown"; "sub/Plan.MD" ] (List.map (fun (f : Git_source.file) -> f.path) snap.files);
      let reasons = List.map (fun (s : Git_source.skipped) -> (s.path, s.reason)) snap.skipped in
      Alcotest.(check (list (pair string string))) "reasons"
        [ ("guide.md", "larger than 12 bytes"); ("link.md", "symlink") ] reasons;
      Alcotest.(check bool) "complete" true snap.complete);
  let limits = { Git_source.default_limits with max_files = 1 } in
  match Git_source.snapshot ~limits ~root ~ref_:"HEAD" ~path:"docs" () with
  | Error e -> Alcotest.fail e.message
  | Ok snap ->
      Alcotest.(check int) "one file" 1 (List.length snap.files);
      Alcotest.(check string) "first page" "guide.md" (List.hd snap.files).path;
      Alcotest.(check bool) "listing hit a bound" false snap.complete;
      let reasons = List.map (fun (s : Git_source.skipped) -> (s.path, s.reason)) snap.skipped in
      Alcotest.(check (list (pair string string))) "bound reason"
        [ ("link.md", "symlink"); ("notes.markdown", "snapshot bound reached"); ("sub/Plan.MD", "snapshot bound reached") ] reasons

let test_whole_repo () =
  let root = make_repo () in
  match Git_source.snapshot ~root ~ref_:"HEAD" ~path:"" () with
  | Error e -> Alcotest.fail e.message
  | Ok snap ->
      let paths = List.map (fun (f : Git_source.file) -> f.path) snap.files in
      Alcotest.(check (list string)) "all markdown in the repo" [ "README.md"; "docs/guide.md"; "docs/notes.markdown"; "docs/sub/Plan.MD" ] paths

let test_repo_untouched () =
  let root = make_repo () in
  let before = git root [ "for-each-ref" ] in
  (match Git_source.snapshot ~root ~ref_:"HEAD" ~path:"docs" () with
  | Error e -> Alcotest.fail e.message
  | Ok _ -> ());
  Alcotest.(check string) "refs unchanged" before (git root [ "for-each-ref" ]);
  let st = Unix.stat (Filename.concat root ".git") in
  ignore st

let test_current_revision () =
  let root = make_repo () in
  let rev = String.trim (git root [ "rev-parse"; "HEAD" ]) in
  Alcotest.(check (option string)) "current revision" (Some rev) (Git_source.current_revision ~root None);
  Alcotest.(check (option string)) "missing" None (Git_source.current_revision ~root (Some "nope"))

let () =
  Alcotest.run "ingest_git"
    [
      ( "git_source",
        [
          Alcotest.test_case "snapshot at one commit in three calls" `Quick test_snapshot;
          Alcotest.test_case "default ref: origin/HEAD" `Quick test_default_ref_origin_head;
          Alcotest.test_case "default ref: HEAD" `Quick test_default_ref_head;
          Alcotest.test_case "bad refs" `Quick test_bad_ref;
          Alcotest.test_case "bounds skip by name and mark incomplete" `Quick test_bounds;
          Alcotest.test_case "whole repo" `Quick test_whole_repo;
          Alcotest.test_case "repository untouched" `Quick test_repo_untouched;
          Alcotest.test_case "current revision" `Quick test_current_revision;
        ] );
    ]
