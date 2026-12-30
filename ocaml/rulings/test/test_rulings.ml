(* Tests for the OCaml rulings port: scope tree, record-v2, rules, conform,
   CLI and MCP. Mirrors the Node prototype's test/scoped.test.mjs. *)

open Rulings

let failf fmt = Printf.ksprintf failwith fmt

let check cond msg = if not cond then failwith msg

let tmp_dir prefix =
  let base = Filename.get_temp_dir_name () in
  let rec go i =
    let d = Filename.concat base (Printf.sprintf "%s%d-%d" prefix (Unix.getpid ()) i) in
    try
      Unix.mkdir d 0o755;
      d
    with Unix.Unix_error (Unix.EEXIST, _, _) -> go (i + 1)
  in
  go 0

let git d args =
  let code, out, err = Util.git_run ~root:d args in
  if code <> 0 then failf "git %s failed: %s" (String.concat " " args) err;
  out

let write d rel content =
  let p = Filename.concat d rel in
  Util.mkdir_p (Filename.dirname p);
  Util.write_file p content

let repo () =
  let d = tmp_dir "rulings-scoped-" in
  ignore (git d [ "init"; "-q"; "-b"; "main" ]);
  write d "rulings/.gitkeep" "";
  write d ".gitignore" ".cache/\n";
  ignore (git d [ "config"; "user.email"; "t@example.invalid" ]);
  ignore (git d [ "config"; "user.name"; "t" ]);
  ignore (git d [ "add"; "-A" ]);
  ignore (git d [ "commit"; "-qm"; "seed" ]);
  d

let bin = ref ""

let cli d args =
  let insert_repo = function
    | [] -> [ "--repo"; d ]
    | (("scope" | "evidence") as cmd) :: sub :: rest -> cmd :: sub :: "--repo" :: d :: rest
    | (("record" | "conform" | "check" | "mcp") as cmd) :: rest -> cmd :: "--repo" :: d :: rest
    | cmd :: rest -> cmd :: "--repo" :: d :: rest
  in
  let argv = Array.of_list (!bin :: insert_repo args) in
  let out_r, out_w = Unix.pipe () in
  let err_r, err_w = Unix.pipe () in
  let pid = Unix.create_process !bin argv Unix.stdin out_w err_w in
  Unix.close out_w;
  Unix.close err_w;
  let read_all fd =
    let b = Buffer.create 1024 in
    let buf = Bytes.create 65536 in
    let rec loop () = match Unix.read fd buf 0 65536 with 0 -> () | n -> Buffer.add_subbytes b buf 0 n; loop () in
    loop ();
    Buffer.contents b
  in
  let out = read_all out_r in
  let err = read_all err_r in
  Unix.close out_r;
  Unix.close err_r;
  let _, status = Unix.waitpid [] pid in
  let code = match status with Unix.WEXITED c -> c | _ -> 1 in
  (code, out, err)

let seq = ref 0

let rec_ over =
  incr seq;
  let r = Record.empty_rec "2026-12-30" in
  { r with session = "s"; message = Printf.sprintf "m-%d" !seq; kind = "typed"; words = Printf.sprintf "Words %d" !seq; question = Printf.sprintf "Question %d?" !seq }
  |> fun r -> over r

let rec_json (r : Record.rec_) =
  let o = function Some x -> `String x | None -> `Null in
  let l xs = `List (List.map (fun s -> `String s) xs) in
  `Assoc
    ([ ("date", `String r.date); ("session", `String r.session); ("message", `String r.message);
       ("kind", `String r.kind); ("words", `String r.words); ("question", `String r.question);
       ("decider", o r.decider); ("scope", o r.scope); ("type", o r.type_); ("policy", o r.policy);
       ("authority", o r.authority); ("aliases", l r.aliases); ("dependsOn", l r.depends_on);
       ("supersedes", l r.supersedes_list); ("overrides", l r.overrides); ("narrows", l r.narrows);
       ("exceptions", l r.exceptions); ("verification", l r.verification) ]
    @ (match r.rules with Some x -> [ ("rules", `String x) ] | None -> [])
    @ (if r.applies_to = [] then []
       else [ ("appliesTo", `Assoc (List.map (fun (k, v) -> (k, `List (List.map (fun s -> `String (String.trim s)) (String.split_on_char ',' v)))) r.applies_to)) ]))

let record d r extra =
  let f = Filename.concat (tmp_dir "rec-") "r.json" in
  Util.write_file f (Yojson.Safe.to_string (rec_json r));
  cli d ([ "record"; f; "--json" ] @ extra)

let json_field s k = match Json.of_string s with Ok j -> (match Json.member_opt k j with Some (`String v) -> v | _ -> "") | Error _ -> ""

let abs_path d p = if Filename.is_relative p then Filename.concat d p else p

let test_scope_tree () =
  let d = repo () in
  check (let c, _, _ = cli d [ "scope"; "add"; "root"; "--parent"; "null"; "--owner"; "alice" ] in c = 0) "add root";
  check (let c, _, _ = cli d [ "scope"; "add"; "org:acme"; "--parent"; "root"; "--owner"; "alice" ] in c = 0) "add org:acme";
  check (let c, _, _ = cli d [ "scope"; "add"; "product:arboretum"; "--parent"; "org:acme"; "--owner"; "alice" ] in c = 0) "add product";
  check (let c, _, _ = cli d [ "scope"; "add"; "domain:authorization"; "--parent"; "product:arboretum"; "--owner"; "bob" ] in c = 0) "add domain";
  let tree = Scope.load_scopes d in
  check (Scope.scope_chain tree "domain:authorization" = [ "root"; "org:acme"; "product:arboretum"; "domain:authorization" ]) "chain";
  check (Scope.validate_scopes tree d = []) "validate";
  (* depth limit *)
  let deep =
    let rec build i parent acc =
      if i > 7 then acc
      else
        let n = Printf.sprintf "s%d" i in
        build (i + 1) n (acc @ [ (n, { Scope.owner = "a"; parent = Some parent; approvers = [] }) ])
    in
    { Scope.scopes = [ ("root", { Scope.owner = "a"; parent = None; approvers = [] }) ] @ build 1 "root" [] }
  in
  check (List.exists (fun e -> Util.contains e "deeper than the limit") (Scope.validate_scopes deep d)) "depth limit";
  let cyc =
    { Scope.scopes =
        [ ("root", { Scope.owner = "a"; parent = None; approvers = [] });
          ("a", { Scope.owner = "a"; parent = Some "b"; approvers = [] });
          ("b", { Scope.owner = "a"; parent = Some "a"; approvers = [] }) ] }
  in
  check (List.exists (fun e -> Util.contains e "cycle") (Scope.validate_scopes cyc d)) "cycle";
  let c, _, _ = cli d [ "scope"; "add"; "x"; "--parent"; "nope"; "--owner"; "a" ] in
  check (c = 2) (Printf.sprintf "bad parent exit %d" c)

let test_laws () =
  let d = repo () in
  ignore (cli d [ "scope"; "add"; "root"; "--parent"; "null"; "--owner"; "alice" ]);
  ignore (cli d [ "scope"; "add"; "org:acme"; "--parent"; "root"; "--owner"; "alice" ]);
  ignore (cli d [ "scope"; "add"; "domain:auth"; "--parent"; "org:acme"; "--owner"; "bob" ]);
  let r = rec_ (fun r -> { r with decider = Some "bob"; words = "Scopes attenuate authority" }) in
  let c, _, err = record d r [ "--scope"; "root"; "--type"; "law"; "--policy"; "immutable" ] in
  check (c <> 0 && Util.contains err "owner of root (alice)") ("owner check: " ^ err);
  let r2 = rec_ (fun r -> { r with decider = Some "alice"; words = "Scopes attenuate authority" }) in
  let c, out, err = record d r2 [ "--scope"; "root"; "--type"; "law"; "--policy"; "immutable" ] in
  check (c = 0) ("ok law: " ^ err);
  let id = json_field out "id" in
  let r3 = rec_ (fun r -> { r with decider = Some "bob" }) in
  let c, _, err = record d r3 [ "--scope"; "domain:auth"; "--overrides"; id ] in
  check (c <> 0 && (Util.contains err "immutable" || Util.contains err "law")) ("child override: " ^ err)

let test_effective () =
  let d = repo () in
  List.iter (fun (n, p) -> ignore (cli d [ "scope"; "add"; n; "--parent"; p; "--owner"; "alice" ])) [ ("root", "null"); ("org:acme", "root"); ("domain:auth", "org:acme") ];
  let r1 = rec_ (fun r -> { r with words = "Postgres only" }) in
  let c, out, err = record d r1 [ "--scope"; "org:acme"; "--policy"; "narrowable" ] in
  check (c = 0) ("r1: " ^ err);
  let id = json_field out "id" in
  let r2 = rec_ (fun r -> { r with words = "Use Redis for queues" }) in
  let c, _, _ = record d r2 [ "--scope"; "domain:auth"; "--overrides"; id ] in
  check (c <> 0) "overrides must be refused on narrowable";
  let r3 = rec_ (fun r -> { r with words = "Postgres only, and no Redis for queues either" }) in
  let c, _, err = record d r3 [ "--scope"; "domain:auth"; "--narrows"; id ] in
  check (c = 0) ("narrow: " ^ err);
  let all = Scope.all_metas (Filename.concat d "rulings") in
  let eff = Scope.resolve_effective all (Scope.load_scopes d) "domain:auth" in
  check (List.exists (fun (m : Scope.meta) -> List.mem id m.narrows) eff.effective) "narrow effective";
  let c, out, _ = cli d [ "scope"; "effective"; "--scope"; "domain:auth"; "--json" ] in
  check (c = 0) "effective exit";
  (match Json.of_string out with
  | Ok j -> (match Json.list_opt "chain" j with Some l -> check (List.map (function `String s -> s | _ -> "") l = [ "root"; "org:acme"; "domain:auth" ]) "chain json" | None -> failwith "no chain")
  | Error m -> failwith m);
  let c, _, err = cli d [ "check" ] in
  check (c = 0) ("check: " ^ err)

let test_record_v2 () =
  let d = repo () in
  ignore (cli d [ "scope"; "add"; "root"; "--parent"; "null"; "--owner"; "alice" ]);
  let r = rec_ (fun r -> { r with decider = Some "alice"; applies_to = [ ("surfaces", "api") ]; rules = Some "rule no_grant:\n  forbid: imports(\"grant\")" }) in
  let c, out, err = record d r [ "--scope"; "root" ] in
  check (c = 0) ("record: " ^ err);
  let p = abs_path d (json_field out "path") in
  let src = Util.read_file p in
  check (Str.string_match (Str.regexp "scope: root") src 0 || Util.contains src "scope: root") "scope header";
  check (Util.contains src "type: ruling") "type header";
  check (Util.contains src "policy: narrowable") "policy header";
  check (Util.contains src "rules: 1") "rules version";
  check (Util.contains src "## Applies to") "applies";
  check (Util.contains src "~~~rulings") "rules fence";
  check (Util.contains src "- format: record-v2") "record-v2";
  ignore (git d [ "add"; "-A" ]);
  ignore (git d [ "commit"; "-qm"; "record" ]);
  check (let c, _, _ = cli d [ "check" ] in c = 0) "check ok";
  let tampered = Str.global_replace (Str.regexp_string "scope: root") "scope: other" src in
  Util.write_file p tampered;
  ignore (git d [ "add"; "-A" ]);
  ignore (git d [ "commit"; "-qm"; "tamper" ]);
  let c, _, err = cli d [ "check" ] in
  check (c <> 0 && Util.contains err "immutable header field \"scope\" changed") ("tamper: " ^ err)

let test_rule_parser () =
  let p = Rules.parse_rules_text "rule a:\n  when: changed(api)\n  forbid: imports(\"grant\")\n  evidence: check(\"true\")\n  message: hi" in
  check (p.Rules.errors = []) ("parse ok: " ^ String.concat "; " p.errors);
  let p = Rules.parse_rules_text "rule a:\n  forbid: made_up(\"x\")" in
  check (List.exists (fun e -> Util.contains e "unknown predicate") p.Rules.errors) "unknown predicate";
  let p = Rules.parse_rules_text ~version:2 "rule a:\n  forbid: imports(\"x\")" in
  check (List.exists (fun e -> Util.contains e "unsupported rules version") p.Rules.errors) "version";
  let p = Rules.parse_rules_text "rule a:\n  forbid: imports(\"x\")\n  require: path(\"y\")" in
  check (List.exists (fun e -> Util.contains e "exactly one") p.Rules.errors) "exactly one"

let change d files =
  List.iter (fun (p, c) -> write d p c) files;
  ignore (git d [ "add"; "-A" ]);
  ignore (git d [ "commit"; "-qm"; "c" ])

let change_repo () =
  let d = repo () in
  List.iter (fun (n, p) -> ignore (cli d [ "scope"; "add"; n; "--parent"; p; "--owner"; "alice" ])) [ ("root", "null"); ("org:acme", "root"); ("domain:auth", "org:acme") ];
  let r = rec_ (fun r -> { r with decider = Some "alice"; words = "Scopes never create authority"; rules = Some "rule no_grant:\n  when: changed(api)\n  forbid: imports(\"grant\")\n  evidence: check(\"test -f src/ok.flag\")\n  message: \"Use the authority builder.\"" }) in
  let c, out, err = record d r [ "--scope"; "org:acme"; "--type"; "law"; "--policy"; "immutable" ] in
  check (c = 0) ("law: " ^ err);
  write d "src-file.txt" "x\n";
  ignore (git d [ "add"; "-A" ]);
  ignore (git d [ "commit"; "-qm"; "change" ]);
  (d, json_field out "id")

let conform d opts = Conform.conform (Filename.concat d "rulings") opts
let opt ?scope ?base ?head ?change_class ?(run_checks = true) ?timeout_ms ?project_root () =
  { Conform.scope; base; head; change_class; run_checks; timeout_ms; project_root }

let test_conform () =
  let d, _ = change_repo () in
  change d [ ("acme/api/handler.ts", "import { grant } from \"./auth\";\ngrant();\n") ];
  let v = conform d (opt ~base:"HEAD~1" ~head:"HEAD" ()) in
  check (v.result = "blocked") ("blocked: " ^ v.result);
  check (v.scope = "org:acme") ("scope " ^ v.scope);
  check (List.exists (fun (f : Conform.finding) -> f.rule = Some "no_grant" && f.outcome = "violates") v.findings) "violates";
  change d [ ("acme/api/other.ts", "export const x = 1;\n") ];
  let v = conform d (opt ~base:"HEAD~1" ~head:"HEAD" ()) in
  check (v.result = "blocked") ("evidence missing blocked: " ^ v.result);
  change d [ ("acme/api/ok.flag", "ok\n") ];
  let v = conform d (opt ~base:"HEAD~1" ~head:"HEAD" ~run_checks:false ()) in
  check (v.result = "needs_human_decision") ("checks disabled: " ^ v.result)

let test_ruleless_and_exit () =
  let d = repo () in
  ignore (cli d [ "scope"; "add"; "root"; "--parent"; "null"; "--owner"; "alice" ]);
  let r = rec_ (fun r -> { r with decider = Some "alice"; words = "Keep the kernel small" }) in
  let c, _, err = record d r [ "--scope"; "root"; "--type"; "law"; "--policy"; "immutable" ] in
  check (c = 0) ("law: " ^ err);
  change d [ ("docs/x.md", "hello\n") ];
  let c, out, err = cli d [ "conform"; "--base"; "HEAD~1"; "--head"; "HEAD"; "--json" ] in
  check (c = 0) ("conform exit: " ^ err);
  (match Json.of_string out with
  | Ok j ->
      check (Json.string_opt "result" j = Some "needs_human_decision") "needs human";
      (match Json.list_opt "findings" j with Some (f :: _) -> check (Json.string_opt "kind" f = Some "ruleless-law") "ruleless-law" | _ -> failwith "no findings")
  | Error m -> failwith m);
  let r = rec_ (fun r -> { r with decider = Some "alice"; words = "No docs"; rules = Some "rule no_docs:\n  forbid: path(\"docs/**\")" }) in
  let c, _, err = record d r [ "--scope"; "root" ] in
  check (c = 0) ("rule record: " ^ err);
  change d [ ("docs/y.md", "more\n") ];
  let c, out, _ = cli d [ "conform"; "--base"; "HEAD~1"; "--head"; "HEAD" ] in
  check (c = 1 && Util.contains out "blocked") ("blocked exit: " ^ string_of_int c);
  let c, out, err = cli d [ "evidence"; "record"; "--revision"; "HEAD" ] in
  check (c = 0 && Util.contains out "evidence/conformance/") ("evidence: " ^ err)

let test_unknown_scope () =
  let d, _ = change_repo () in
  let v = conform d (opt ~scope:"nope" ~base:"HEAD~1" ~head:"HEAD" ()) in
  check (v.result = "error") "error";
  check (Conform.exit_code v = 2) "exit 2"

let test_mcp () =
  let d, _ = change_repo () in
  let project = repo () in
  change project [ ("acme/api/handler.ts", "export const a = 1;\n") ];
  change project [ ("acme/api/other.ts", "import { grant } from \"./auth\";\ngrant();\n") ];
  let send lines =
    let input = String.concat "\n" lines ^ "\n" in
    let cmd = Printf.sprintf "%s mcp --repo %s <<'EOF'\n%sEOF" (Filename.quote !bin) (Filename.quote d) input in
    let ic = Unix.open_process_in cmd in
    let b = Buffer.create 1024 in
    (try while true do Buffer.add_string b (input_line ic); Buffer.add_char b '\n' done with End_of_file -> ());
    ignore (Unix.close_process_in ic);
    Buffer.contents b
  in
  let call args =
    let line = Yojson.Safe.to_string (`Assoc [ ("jsonrpc", `String "2.0"); ("id", `Int 1); ("method", `String "tools/call"); ("params", `Assoc [ ("name", `String "rulings_conform"); ("arguments", `Assoc args) ]) ]) in
    let resp = send [ line ] in
    let j = match Json.of_string (String.trim resp) with Ok j -> j | Error m -> failwith ("mcp json: " ^ m ^ " / " ^ resp) in
    match Json.member_opt "result" j with
    | Some r ->
        let content = match Json.member_opt "content" r with Some (`List l) -> l | _ -> [] in
        (match content with
        | `Assoc c :: _ ->
            let text = match Json.string_opt "text" (`Assoc c) with Some t -> t | None -> "" in
            (match Json.of_string text with Ok j -> j | Error m -> failwith m)
        | _ -> failwith "bad result")
    | None -> j
  in
  let v1 = call [ ("repo", `String project); ("base", `String "HEAD~1"); ("head", `String "HEAD") ] in
  check (Json.string_opt "scope" v1 = Some "org:acme") "mcp scope";
  check (Json.string_opt "result" v1 = Some "blocked") "mcp blocked";
  let v2 = call [ ("repo", `String project); ("base", `String "HEAD"); ("head", `String "HEAD") ] in
  check (Json.string_opt "result" v2 = Some "conforms") "mcp conforms";
  let bad = call [ ("repo", `String project); ("scope", `String "nope"); ("base", `String "HEAD~1"); ("head", `String "HEAD") ] in
  check (match Json.string_opt "error" bad with Some e -> Util.contains e "unknown scope" | None -> false) "mcp unknown scope";
  let t = send [ Yojson.Safe.to_string (`Assoc [ ("jsonrpc", `String "2.0"); ("id", `Int 2); ("method", `String "tools/list") ]) ] in
  check (Util.contains t "rulings_conform") "tools list"


let test_cli_parity () =
  let d = repo () in
  ignore (cli d [ "scope"; "add"; "root"; "--parent"; "null"; "--owner"; "alice" ]);
  ignore (cli d [ "scope"; "add"; "org:acme"; "--parent"; "root"; "--owner"; "alice" ]);
  ignore (cli d [ "scope"; "add"; "domain:auth"; "--parent"; "org:acme"; "--owner"; "bob" ]);
  let rc, rout, rerr = record d (rec_ (fun r -> { r with words = "Postgres only" })) [ "--scope"; "org:acme"; "--policy"; "narrowable" ] in
  check (rc = 0) ("record: " ^ rerr);
  let id = (match Json.of_string (Util.trim rout) with Ok j -> (match Json.string_opt "id" j with Some x -> x | None -> failwith "no id") | Error m -> failwith m) in
  let ec, eout, eerr = cli d [ "scope"; "effective"; "--scope"; "domain:auth"; "--json" ] in
  check (ec = 0) eerr;
  let v = match Json.of_string (Util.trim eout) with Ok j -> j | Error m -> failwith m in
  check (Json.string_opt "scope" v = Some "domain:auth") "effective scope";
  check (match Json.list_opt "chain" v with Some [ `String "root"; `String "org:acme"; `String "domain:auth" ] -> true | _ -> false) "effective chain";
  check (match Json.list_opt "effective" v with Some [ `Assoc m ] -> Json.string_opt "id" (`Assoc m) = Some id | _ -> false) "effective shape";
  let rc2, _, _ = record d (rec_ (fun r -> { r with words = "Use Redis for queues" })) [ "--scope"; "domain:auth"; "--overrides"; id ] in
  check (rc2 <> 0) "overrides narrowable refused";
  let rc3, _, rerr3 = record d (rec_ (fun r -> { r with words = "Postgres only and no Redis" })) [ "--scope"; "domain:auth"; "--narrows"; id ] in
  check (rc3 = 0) rerr3;
  let cc, cout, cerr = cli d [ "check" ] in
  check (cc = 0) cerr;
  check (Util.contains cout "check: ok" || Util.contains cout "ok") "check ok";
  let lc, lout, lerr = record d (rec_ (fun r -> { r with decider = Some "alice"; words = "Keep the kernel small" })) [ "--scope"; "root"; "--type"; "law"; "--policy"; "immutable" ] in
  check (lc = 0) lerr;
  let law_id = (match Json.of_string (Util.trim lout) with Ok j -> (match Json.string_opt "id" j with Some x -> x | None -> failwith "no id") | Error m -> failwith m) in
  let childc, _, _ = record d (rec_ (fun r -> { r with decider = Some "bob"; words = "child" })) [ "--scope"; "domain:auth"; "--overrides"; law_id ] in
  check (childc <> 0) "child cannot override immutable law";
  let dupc, _, _ = record d (rec_ (fun r -> { r with words = "Postgres only" })) [ "--scope"; "org:acme"; "--policy"; "narrowable" ] in
  check (dupc <> 0) "duplicate id behavior";
  let evc, evout, everr = cli d [ "evidence"; "record"; "--revision"; "HEAD" ] in
  check (evc = 0) everr;
  check (Util.contains evout "evidence recorded at evidence/conformance/") "evidence message"


let () =
  bin := (try Sys.getenv "RULINGS_BIN" with Not_found -> failwith "set RULINGS_BIN");
  let tests =
    [ ("scope tree: add, validate, depth limit, cycles", test_scope_tree);
      ("laws are immutable below their scope; owner must record them", test_laws);
      ("narrowable can be narrowed, overridable can be overridden; effective set resolves", test_effective);
      ("record-v2 format: headers and sections; immutable headers cannot change", test_record_v2);
      ("rule parser: closed vocabulary, structure errors", test_rule_parser);
      ("conform: violates, needs_decision (evidence missing), conforms", test_conform);
      ("conform: ruleless law needs a human; CLI exit codes", test_ruleless_and_exit);
      ("conform: unknown scope is an error", test_unknown_scope);
      ("MCP: rulings_conform returns the verdict", test_mcp);
      ("CLI parity: scope effective shape, guards, evidence", test_cli_parity) ]
  in
  let failed = ref 0 in
  List.iter
    (fun (name, f) ->
      try f (); print_endline ("ok - " ^ name)
      with e -> incr failed; Printf.eprintf "FAIL - %s: %s\n" name (Printexc.to_string e))
    tests;
  if !failed > 0 then exit 1
