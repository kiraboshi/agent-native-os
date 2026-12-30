(* Tests for Redact: every credential family and ordinary text untouched. *)

open Agentkb

let sample_anthropic = "sk-ant-" ^ String.make 24 'a'
let sample_openai = "sk-proj-" ^ String.make 24 'b'
let sample_github = "ghp_" ^ String.make 24 'd'
let sample_slack = "xoxb-1234567890-abcdef"
let sample_aws = "AKIA" ^ "ABCDEFGHIJKLMNOP"
let sample_google = "AIza" ^ String.make 34 'e'
let sample_jwt = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c"

let assert_redacted kind input =
  let r = Redact.redact input in
  Alcotest.(check bool) (kind ^ " replaced") true
    (String.length r.Redact.text > 0 && not (String.equal r.Redact.text input));
  Alcotest.(check bool) (kind ^ " token present") true
    (let needle = "[redacted:" ^ kind ^ "]" in
     let n = String.length needle and m = String.length r.Redact.text in
     let rec find i = i + n <= m && (String.sub r.Redact.text i n = needle || find (i + 1)) in
     find 0);
  Alcotest.(check bool) (kind ^ " counted") true (List.mem_assoc kind r.Redact.counts)

let families () =
  assert_redacted "private-key" "-----BEGIN RSA PRIVATE KEY-----\nMIIEowIBAAKCAQEA\n-----END RSA PRIVATE KEY-----";
  assert_redacted "anthropic-key" sample_anthropic;
  assert_redacted "openai-key" sample_openai;
  assert_redacted "openai-key" sample_openai;
  assert_redacted "openai-key" ("sk-svcacct-" ^ String.make 24 'c');
  assert_redacted "github-token" sample_github;
  assert_redacted "slack-token" sample_slack;
  assert_redacted "aws-key" sample_aws;
  assert_redacted "google-key" sample_google;
  assert_redacted "jwt" sample_jwt;
  assert_redacted "bearer" "Authorization: Bearer abcdefghijklmnopqrstuvwxyz";
  assert_redacted "url-credential" "postgres://user:secretpass@db.example.com:5432/kb";
  assert_redacted "labelled-secret" "api_key = \"supersecretvalue123\""

let line_count () =
  let text = "before\n-----BEGIN RSA PRIVATE KEY-----\nAAAA\nBBBB\n-----END RSA PRIVATE KEY-----\nafter\n" in
  let r = Redact.redact text in
  let count_nl s = String.fold_left (fun n c -> if c = '\n' then n + 1 else n) 0 s in
  Alcotest.(check int) "line count preserved" (count_nl text) (count_nl r.Redact.text)

let ordinary () =
  let text = "The knowledge base stores pages and turns. No secrets here: version 1.2.3, sha256:abc." in
  let r = Redact.redact text in
  Alcotest.(check string) "untouched" text r.Redact.text;
  Alcotest.(check (list (pair string int))) "no counts" [] r.Redact.counts

let () =
  Alcotest.run "core_redact"
    [
      ("redact",
       [
         Alcotest.test_case "families" `Quick families;
         Alcotest.test_case "line count" `Quick line_count;
         Alcotest.test_case "ordinary text" `Quick ordinary;
       ]);
    ]
