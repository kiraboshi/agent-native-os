(* Service core tests against Store_fake: registration, sync, reads, refs,
   capabilities, memory, jobs, generations, tokens. *)

open Agentkb
open Alcotest

let tmp_dir () =
  let d = Filename.concat (Filename.get_temp_dir_name ()) (Printf.sprintf "agentkb-test-%s" (Ids.random_hex 6)) in
  Unix.mkdir d 0o755;
  d

let write_file path content =
  let oc = open_out path in
  output_string oc content;
  close_out oc

let rec mkdir_p path =
  if not (Sys.file_exists path) then (
    mkdir_p (Filename.dirname path);
    Unix.mkdir path 0o755)

let git_root () =
  let root = tmp_dir () in
  ignore (Sys.command (Printf.sprintf "git -C %s init -q 2>/dev/null" root));
  ignore (Sys.command (Printf.sprintf "git -C %s config user.email t@example.com" root));
  ignore (Sys.command (Printf.sprintf "git -C %s config user.name T" root));
  root

let add_doc root path content =
  let full = Filename.concat root path in
  mkdir_p (Filename.dirname full);
  write_file full content

let commit root msg =
  ignore (Sys.command (Printf.sprintf "git -C %s add -A >/dev/null 2>&1 && git -C %s commit -qm %s >/dev/null 2>&1" root root msg));
  match Git_source.current_revision ~root None with Some r -> r | None -> failwith "no revision"

let cfg = Config.default ()

let empty_mem_cfg () : Memory_source.config =
  {
    Memory_source.env =
      {
        Harness_sig.home = "/nonexistent-home";
        dsh_home = "/nonexistent-dsh";
        codex_home = "/nonexistent-codex";
        pi_home = "/nonexistent-pi";
        omp_home = "/nonexistent-omp";
        extra_roots = [];
      };
    harnesses = [];
    since = 0.;
    max_files = 10;
    limits = Reducer.default_limits;
    automated_roots = [];
    sessions_base = "sessions";
    sessions_owner = Some "human:alice";
    now = 1000.;
  }



let admin_token () : Store_sig.token =
  {
    token_id = "tok-admin";
    token_hash = "";
    principal_id = "human:alice";
    capabilities = [ Store_sig.Admin ];
    project_scope = None;
    memory_owner = Some "human:alice";
    expires_at = None;
    revoked_at = None;
  }

let reader_token ?(scope = None) ?(caps = [ Store_sig.Read ]) () : Store_sig.token =
  {
    token_id = "tok-reader";
    token_hash = "";
    principal_id = "human:bob";
    capabilities = caps;
    project_scope = scope;
    memory_owner = Some "human:bob";
    expires_at = None;
    revoked_at = None;
  }

let ok_json = function Ok j -> j | Error e -> failwith (Printf.sprintf "expected Ok, got %s: %s" (Err.code_name e.Err.code) e.Err.message)

let jstr k j = Option.value (Json.string_opt k j) ~default:""
let jint k j = Option.value (Json.int_opt k j) ~default:(-1)
let jbool k j = Option.value (Json.bool_opt k j) ~default:false
let jlist k j = Option.value (Json.list_opt k j) ~default:[]
let jassoc k j = match Json.member_opt k j with Some x -> x | None -> `Assoc []

let expect_err code = function
  | Ok _ -> failwith "expected Error"
  | Error e -> check string "error code" code (Err.code_name e.Err.code)

let setup_store () =
  let store = Store_fake.create () in
  let svc = Service.Fake.make ~store ~config:cfg ~now:(fun () -> 1000.) () in
  (store, svc)

let register_demo root svc =
  ok_json (Service.Fake.register_project svc ~token:(admin_token ()) ~root ~name:(Some "demo") ~ref_:(Some "HEAD") ~path:(Some "docs") ~description:None)

let () =
  let open Alcotest in
  run "service"
    [
      ( "register",
        [
          (
            "register project makes library and memory bases", `Quick, fun () ->
              let root = git_root () in
              add_doc root "docs/a.md" "# Alpha\n\nAlpha body text.\n";
              add_doc root "docs/b.md" "# Beta\n\nSee [alpha](a.md).\n";
              let _rev = commit root "init" in
              let _store, svc = setup_store () in
              let j = register_demo root svc in
              let base = jassoc "base" j in
              check string "library base name" "demo" (jstr "name" base);
              check string "memory base name" "demo-sessions" (jstr "memoryBase" j);
              let list = ok_json (Service.Fake.list_bases svc ~token:(admin_token ())) in
              let bases = jlist "bases" list in
              check int "two bases visible to admin" 2 (List.length bases);
              let proj = ok_json (Service.Fake.list_projects svc ~token:(admin_token ())) in
              check int "one project" 1 (List.length (jlist "projects" proj));
              expect_err (Err.code_name (Err.Capability_required "admin:register"))
                (Service.Fake.register_project svc ~token:(reader_token ()) ~root ~name:(Some "x") ~ref_:None ~path:None ~description:None);
              expect_err (Err.code_name Err.Conflict)
                (Service.Fake.register_project svc ~token:(admin_token ()) ~root ~name:(Some "demo") ~ref_:None ~path:None ~description:None) );
          (
            "register defaults to the whole repository", `Quick, fun () ->
              let root = git_root () in
              add_doc root "README.md" "---\ntype: guide\ntitle: Root\n---\n\n# Root\n\nroot body about compilers.\n";
              add_doc root "docs/a.md" "---\ntype: doc\ntitle: Alpha\n---\n\n# Alpha\n\nalpha body.\n";
              let _rev = commit root "init" in
              let _store, svc = setup_store () in
              let j =
                ok_json
                  (Service.Fake.register_project svc ~token:(admin_token ()) ~root ~name:(Some "whole")
                     ~ref_:(Some "HEAD") ~path:None ~description:None)
              in
              let proj = jassoc "project" j in
              check string "path is the repo root" "" (jstr "path" proj);
              let _ = ok_json (Service.Fake.sync_library svc ~token:(admin_token ()) ~kb:"whole" ~force:true) in
              let r = ok_json (Service.Fake.search_one svc ~token:(reader_token ()) ~kb:"whole" ~query:"compilers" ~limit:10 ()) in
              check int "root page found" 1 (List.length (jlist "results" r));
              let hit = List.hd (jlist "results" r) in
              check string "root page path" "README.md" (jstr "path" hit) );
          (
            "register refuses non-git dir", `Quick, fun () ->
              let root = tmp_dir () in
              let _store, svc = setup_store () in
              expect_err (Err.code_name (Err.Invalid_argument "root"))
                (Service.Fake.register_project svc ~token:(admin_token ()) ~root ~name:None ~ref_:None ~path:None ~description:None) );
          (
            "remove_project retires its library and memory bases", `Quick, fun () ->
              let root = git_root () in
              add_doc root "docs/a.md" "# Alpha\n\nAlpha body text.\n";
              let _rev = commit root "init" in
              let store, svc = setup_store () in
              let reg = register_demo root svc in
              let pid = jstr "id" (jassoc "project" reg) in
              let r = ok_json (Service.Fake.remove_project svc ~token:(admin_token ()) ~id:pid) in
              check bool "removed" true (jbool "removed" r);
              let lib = ok_json (Store_fake.get_base store "demo") in
              let mem = ok_json (Store_fake.get_base store "demo-sessions") in
              check bool "library base retired" true (lib.Store_sig.removed_at <> None);
              check string "library source removed" "removed" lib.Store_sig.source_status;
              check bool "memory base retired" true (mem.Store_sig.removed_at <> None);
              check string "memory source removed" "removed" mem.Store_sig.source_status;
              let list = ok_json (Service.Fake.list_bases svc ~token:(admin_token ())) in
              check int "no bases listed" 0 (List.length (jlist "bases" list)) );
          (
            "remove_base retires one base and hides it from reads", `Quick, fun () ->
              let root = git_root () in
              add_doc root "docs/a.md" "# Alpha\n\nAlpha body text.\n";
              let _rev = commit root "init" in
              let _store, svc = setup_store () in
              let _ = register_demo root svc in
              let r = ok_json (Service.Fake.remove_base svc ~token:(admin_token ()) ~kb:"demo-sessions") in
              check bool "removed" true (jbool "removed" r);
              let list = ok_json (Service.Fake.list_bases svc ~token:(admin_token ())) in
              let names = List.map (fun b -> jstr "name" b) (jlist "bases" list) in
              check (Alcotest.list string) "only the library remains" [ "demo" ] names;
              expect_err (Err.code_name Err.Unknown_base)
                (Service.Fake.get_base svc ~token:(admin_token ()) ~kb:"demo-sessions") );
        ] );
      ( "sync",
        [
          (
            "sync materializes pages and search finds them", `Quick, fun () ->
              let root = git_root () in
              add_doc root "docs/a.md" "# Alpha\n\nAlpha body text about compilers.\n";
              add_doc root "docs/b.md" "# Beta\n\nSee [alpha](a.md).\n";
              let _rev = commit root "init" in
              let store, svc = setup_store () in
              let _ = register_demo root svc in
              let j = ok_json (Service.Fake.sync_library svc ~token:(admin_token ()) ~kb:"demo" ~force:true) in
              check bool "synced" true (jbool "synced" j);
              let r = ok_json (Service.Fake.search_one svc ~token:(reader_token ()) ~kb:"demo" ~query:"compilers" ~limit:10 ()) in
              check int "one hit" 1 (List.length (jlist "results" r));
              let hit = List.hd (jlist "results" r) in
              check string "hit path" "a.md" (jstr "path" hit);
              check string "hit class" "knowledge" (jstr "class" hit);
              check string "hit authority" "local" (jstr "authority" hit);
              let _ = store in
              () );
          (
            "sync is fresh-guarded and force bypasses", `Quick, fun () ->
              let root = git_root () in
              add_doc root "docs/a.md" "# Alpha\n\nbody.\n";
              let _rev = commit root "init" in
              let _store, svc = setup_store () in
              let _ = register_demo root svc in
              let j1 = ok_json (Service.Fake.sync_library svc ~token:(admin_token ()) ~kb:"demo" ~force:true) in
              check bool "first sync" true (jbool "synced" j1);
              let j2 = ok_json (Service.Fake.sync_library svc ~token:(admin_token ()) ~kb:"demo" ~force:false) in
              check bool "fresh no-op" false (jbool "synced" j2) );
          (
            "incremental sync keeps concepts of unchanged pages", `Quick, fun () ->
              let root = git_root () in
              add_doc root "docs/a.md" "---\ntype: doc\ntitle: Alpha\n---\n\n# Alpha\n\nbody a.\n";
              add_doc root "docs/b.md" "---\ntype: doc\ntitle: Beta\n---\n\n# Beta\n\nbody b.\n";
              let _rev = commit root "init" in
              let _store, svc = setup_store () in
              let _ = register_demo root svc in
              let _ = ok_json (Service.Fake.sync_library svc ~token:(admin_token ()) ~kb:"demo" ~force:true) in
              let g1 = ok_json (Service.Fake.graph svc ~token:(reader_token ()) ~kb:"demo" ~type_:None) in
              check int "two concepts after first sync" 2 (List.length (jlist "concepts" g1));
              (* change only b.md: a.md's concept must survive the incremental sync *)
              add_doc root "docs/b.md" "---\ntype: doc\ntitle: Beta\n---\n\n# Beta\n\nbody b changed.\n";
              let _rev = commit root "change b" in
              let _ = ok_json (Service.Fake.sync_library svc ~token:(admin_token ()) ~kb:"demo" ~force:true) in
              let g2 = ok_json (Service.Fake.graph svc ~token:(reader_token ()) ~kb:"demo" ~type_:None) in
              let ids = List.map (fun c -> jstr "conceptId" c) (jlist "concepts" g2) in
              check bool "a.md concept kept" true (List.mem "a" ids);
              check bool "b.md concept kept" true (List.mem "b" ids);
              check int "still two concepts" 2 (List.length ids) );
          (
            "sync refuses memory base and missing capability", `Quick, fun () ->
              let root = git_root () in
              add_doc root "docs/a.md" "# Alpha\n\nbody.\n";
              let _rev = commit root "init" in
              let _store, svc = setup_store () in
              let _ = register_demo root svc in
              expect_err (Err.code_name Err.Read_only)
                (Service.Fake.sync_library svc ~token:(admin_token ()) ~kb:"demo-sessions" ~force:true);
              expect_err (Err.code_name (Err.Capability_required "read"))
                (Service.Fake.sync_library svc ~token:{ (admin_token ()) with capabilities = [] } ~kb:"demo" ~force:true) );
        ] );
      ( "reads",
        [
          (
            "read page and read ref return content, addresses and headings", `Quick, fun () ->
              let root = git_root () in
              add_doc root "docs/a.md" "# Alpha\n\n## Part\n\nAlpha body.\n";
              let _rev = commit root "init" in
              let _store, svc = setup_store () in
              let _ = register_demo root svc in
              ignore (ok_json (Service.Fake.sync_library svc ~token:(admin_token ()) ~kb:"demo" ~force:true));
              let p = ok_json (Service.Fake.read_page svc ~token:(reader_token ()) ~kb:"demo" ~path:"a.md" ~max_bytes:None) in
              check string "title" "a" (jstr "title" p);
              check bool "has contentAddress" true (Json.string_opt "contentAddress" p <> None);
              let ref_ = jstr "ref" p in
              check bool "agentos ref" true (String.length ref_ > 10 && String.sub ref_ 0 10 = "agentos://");
              let r = ok_json (Service.Fake.read_ref svc ~token:(reader_token ()) ~ref_:ref_ ~max_bytes:None) in
              check string "ref path" "a.md" (jstr "path" r);
              check int "two headings" 2 (List.length (jlist "headings" r));
              let pinned = jstr "contentRef" p in
              let r2 = ok_json (Service.Fake.read_ref svc ~token:(reader_token ()) ~ref_:pinned ~max_bytes:None) in
              check string "pinned path" "a.md" (jstr "path" r2);
              expect_err (Err.code_name Err.Not_found)
                (Service.Fake.read_page svc ~token:(reader_token ()) ~kb:"demo" ~path:"missing.md" ~max_bytes:None);
              expect_err (Err.code_name Err.Unknown_base)
                (Service.Fake.read_page svc ~token:(reader_token ()) ~kb:"nope" ~path:"a.md" ~max_bytes:None) );
          (
            "content pin superseded on change", `Quick, fun () ->
              let root = git_root () in
              add_doc root "docs/a.md" "# Alpha\n\nfirst version.\n";
              let _rev = commit root "init" in
              let _store, svc = setup_store () in
              let _ = register_demo root svc in
              ignore (ok_json (Service.Fake.sync_library svc ~token:(admin_token ()) ~kb:"demo" ~force:true));
              let p = ok_json (Service.Fake.read_page svc ~token:(reader_token ()) ~kb:"demo" ~path:"a.md" ~max_bytes:None) in
              let pinned = jstr "contentRef" p in
              add_doc root "docs/a.md" "# Alpha\n\nsecond version.\n";
              ignore (commit root "change");
              ignore (ok_json (Service.Fake.sync_library svc ~token:(admin_token ()) ~kb:"demo" ~force:true));
              expect_err (Err.code_name (Err.Superseded "agentos://knowledge/demo/pages/a.md"))
                (Service.Fake.read_ref svc ~token:(reader_token ()) ~ref_:pinned ~max_bytes:None) );
          (
            "pages list groups directories and files", `Quick, fun () ->
              let root = git_root () in
              add_doc root "docs/a.md" "# A\n\nbody.\n";
              add_doc root "docs/sub/b.md" "# B\n\nbody.\n";
              let _rev = commit root "init" in
              let _store, svc = setup_store () in
              let _ = register_demo root svc in
              ignore (ok_json (Service.Fake.sync_library svc ~token:(admin_token ()) ~kb:"demo" ~force:true));
              let j = ok_json (Service.Fake.pages_list svc ~token:(reader_token ()) ~kb:"demo" ~path:None ~limit:None ~offset:None) in
              let pages = jlist "pages" j in
              check int "two entries at root" 2 (List.length pages);
              let first = List.hd pages in
              check string "directory first" "directory" (jstr "type" first);
              let sub = ok_json (Service.Fake.pages_list svc ~token:(reader_token ()) ~kb:"demo" ~path:(Some "sub") ~limit:None ~offset:None) in
              check string "file in sub" "b.md" (jstr "name" (List.hd (jlist "pages" sub))) );
        ] );
      ( "capabilities",
        [
          (
            "reader without read capability is refused", `Quick, fun () ->
              let root = git_root () in
              add_doc root "docs/a.md" "# Alpha\n\nbody.\n";
              let _rev = commit root "init" in
              let _store, svc = setup_store () in
              let _ = register_demo root svc in
              ignore (ok_json (Service.Fake.sync_library svc ~token:(admin_token ()) ~kb:"demo" ~force:true));
              expect_err (Err.code_name (Err.Capability_required "read"))
                (Service.Fake.search_one svc ~token:(reader_token ~caps:[] ()) ~kb:"demo" ~query:"alpha" ~limit:5 ());
              expect_err (Err.code_name Err.Memory_not_permitted)
                (Service.Fake.search_one svc ~token:(reader_token ()) ~kb:"demo-sessions" ~query:"alpha" ~limit:5 ()) );
          (
            "project scope filters tokens", `Quick, fun () ->
              let root = git_root () in
              add_doc root "docs/a.md" "# Alpha\n\nbody.\n";
              let _rev = commit root "init" in
              let _store, svc = setup_store () in
              let _ = register_demo root svc in
              ignore (ok_json (Service.Fake.sync_library svc ~token:(admin_token ()) ~kb:"demo" ~force:true));
              let t = reader_token ~scope:(Some [ "other" ]) () in
              let j = ok_json (Service.Fake.search_all svc ~token:t ~query:"alpha" ~limit:10 ~per_kb_limit:5 ~boundary_type:None ~source_mode:None ()) in
              check int "no group for out-of-scope base" 0 (List.length (jlist "groups" j));
              check bool "partial failure reported" true (jlist "partialFailures" j <> []) );
        ] );
      ( "memory",
        [
          (
            "memory sync creates the central sessions base", `Quick, fun () ->
              let store, svc = setup_store () in
              let _ = ok_json (Service.Fake.memory_sync svc ~config:(empty_mem_cfg ()) ()) in
              let b = ok_json (Store_fake.get_base store "sessions") in
              check string "base name" "sessions" b.Store_sig.name;
              check bool "no project" true (b.Store_sig.project_id = None);
              check bool "owner set" true (b.Store_sig.owner_principal <> None) );
          (
            "memory sync puts unmapped sessions in the central base with project null", `Quick, fun () ->
              (* a fake harness whose only source has a cwd under no registered project *)
              let store, svc = setup_store () in
              let _ = ok_json (Service.Fake.memory_sync svc ~config:(empty_mem_cfg ()) ()) in
              let b = ok_json (Store_fake.get_base store "sessions") in
              let gen = Option.value b.Store_sig.active_generation ~default:1 in
              (* simulate what the indexer writes: a turn with project null *)
              let content = "## Request\n\nhello\n\n## Response\n\nworld\n" in
              ignore (Store_fake.upsert_turn store ~base_id:b.id ~generation:gen
                        { path = "threads/t-unmapped/turn-1"; title = "hello"; content;
                          content_hash = Content_address.digest_bytes content;
                          metadata = `Assoc [ ("project", `Null); ("engine", `String "dsh"); ("origin", `String "interactive") ] });
              let tok = { (reader_token ~caps:[ Store_sig.Read; Store_sig.Memory ] ()) with principal_id = "human:alice"; memory_owner = Some "human:alice" } in
              let _ = ok_json (Service.Fake.memory_sync svc ~config:(empty_mem_cfg ()) ()) in
              let r = ok_json (Service.Fake.search_one svc ~token:tok ~kb:"sessions" ~query:"hello" ~limit:5 ()) in
              check int "one hit" 1 (List.length (jlist "results" r));
              let r2 = ok_json (Service.Fake.search_one svc ~token:tok ~kb:"sessions" ~query:"hello" ~limit:5
                                  ~filter:{ f_project = Some "demo"; f_engine = None; f_origin = None } ()) in
              check int "filter project excludes the null-project turn" 0 (List.length (jlist "results" r2));
              let r3 = ok_json (Service.Fake.search_one svc ~token:tok ~kb:"sessions" ~query:"hello" ~limit:5
                                  ~filter:{ f_project = None; f_engine = Some "dsh"; f_origin = None } ()) in
              check int "filter engine includes it" 1 (List.length (jlist "results" r3)) );
          (
            "memory wake falls back to the central sessions base", `Quick, fun () ->
              let store, svc = setup_store () in
              let _ = ok_json (Service.Fake.memory_sync svc ~config:(empty_mem_cfg ()) ()) in
              let b = ok_json (Store_fake.get_base store "sessions") in
              let gen = Option.value b.Store_sig.active_generation ~default:1 in
              let content = "## Request\n\ncentral question\n\n## Response\n\nanswer\n" in
              ignore (Store_fake.upsert_turn store ~base_id:b.id ~generation:gen
                        { path = "threads/t1/turn-1"; title = "central question"; content;
                          content_hash = Content_address.digest_bytes content;
                          metadata = `Assoc [ ("project", `Null) ] });
              let tok = { (reader_token ~caps:[ Store_sig.Read; Store_sig.Memory ] ()) with principal_id = "human:alice"; memory_owner = Some "human:alice" } in
              let wake = ok_json (Service.Fake.memory_wake svc ~token:tok ~project:None ~cwd:(Some "/tmp/not-a-project") ~max_lines:(Some 5) ~max_bytes:None ~verbatim_lines:None) in
              check string "central base" "sessions" (jstr "base" wake);
              check int "one turn" 1 (jint "returned" wake) );
          (
            "memory base manifest stats count turns and sync marks the source synced", `Quick, fun () ->
              let store, svc = setup_store () in
              let _ = ok_json (Service.Fake.memory_sync svc ~config:(empty_mem_cfg ()) ()) in
              let b = ok_json (Store_fake.get_base store "sessions") in
              check string "synced after a sync pass" "synced" b.Store_sig.source_status;
              let gen = Option.value b.Store_sig.active_generation ~default:1 in
              let add_turn i =
                let content = Printf.sprintf "## Request\n\nquestion %d alpha\n\n## Response\n\nanswer %d beta\n" i i in
                ignore (Store_fake.upsert_turn store ~base_id:b.id ~generation:gen
                          { path = Printf.sprintf "threads/t1/turn-%d" i; title = "q"; content;
                            content_hash = Content_address.digest_bytes content;
                            metadata = `Assoc [ ("project", `Null) ] })
              in
              add_turn 1;
              add_turn 2;
              let tok = { (reader_token ~caps:[ Store_sig.Read; Store_sig.Memory ] ()) with principal_id = "human:alice"; memory_owner = Some "human:alice" } in
              let m = ok_json (Service.Fake.get_base svc ~token:tok ~kb:"sessions") in
              let stats = jassoc "stats" m in
              check int "pageCount is the turn count" 2 (jint "pageCount" stats);
              check bool "wordCount counts turn words" true (jint "wordCount" stats > 0) );
          (
            "memory base excluded from search_all unless asked and capability held", `Quick, fun () ->
              let root = git_root () in
              add_doc root "docs/a.md" "# Alpha\n\nlibrary body.\n";
              let _rev = commit root "init" in
              let store, svc = setup_store () in
              let reg = register_demo root svc in
              let mem_name = jstr "memoryBase" reg in
              let lib_base = jassoc "base" reg in
              let base_id = jstr "id" lib_base in
              let mem = ok_json (Store_fake.get_base store mem_name) in
              ignore (Store_fake.upsert_turn store ~base_id:mem.id ~generation:1
                        { path = "threads/t1/turn-1"; title = "Alpha turn"; content = "alpha library question"; content_hash = Content_address.digest_bytes "alpha library question"; metadata = `Assoc [] });
              let _ = base_id in
              let j = ok_json (Service.Fake.search_all svc ~token:(reader_token ~caps:[ Store_sig.Read ] ()) ~query:"alpha" ~limit:10 ~per_kb_limit:5 ~boundary_type:None ~source_mode:None ()) in
              check int "no memory groups by default" 0 (List.length (jlist "groups" j));
              let owner_tok = { (reader_token ~caps:[ Store_sig.Read; Store_sig.Memory ] ()) with principal_id = "human:alice"; memory_owner = Some "human:alice" } in
              let j2 = ok_json (Service.Fake.search_all svc ~token:owner_tok ~query:"alpha" ~limit:10 ~per_kb_limit:5 ~boundary_type:(Some "personal") ~source_mode:None ()) in
              check int "memory group when asked" 1 (List.length (jlist "groups" j2)) );
          (
            "memory wake returns a bounded deterministic cover", `Quick, fun () ->
              let root = git_root () in
              add_doc root "docs/a.md" "# Alpha\n\nlibrary body.\n";
              let _rev = commit root "init" in
              let store, svc = setup_store () in
              let reg = register_demo root svc in
              let mem_name = jstr "memoryBase" reg in
              let mem = ok_json (Store_fake.get_base store mem_name) in
              let add_turn i =
                let content = Printf.sprintf "## Request\n\nquestion %d\n\n## Response\n\nanswer %d\n" i i in
                ignore
                  (Store_fake.upsert_turn store ~base_id:mem.id ~generation:1
                     {
                       path = Printf.sprintf "threads/t1/turn-%d" i;
                       title = Printf.sprintf "turn %d" i;
                       content;
                       content_hash = Content_address.digest_bytes content;
                       metadata = `Assoc [ ("startedAt", `String (Printf.sprintf "2026-12-0%dT00:00:00Z" i)) ];
                     })
              in
              for i = 1 to 6 do add_turn i done;
              let tok = { (reader_token ~caps:[ Store_sig.Read; Store_sig.Memory ] ()) with principal_id = "human:alice"; memory_owner = Some "human:alice" } in
              let wake = ok_json (Service.Fake.memory_wake svc ~token:tok ~project:(Some "demo") ~cwd:None ~max_lines:(Some 3) ~max_bytes:None ~verbatim_lines:(Some 1)) in
              check int "three turns returned" 3 (jint "returned" wake);
              check int "total turns" 6 (jint "totalTurns" wake);
              check bool "truncated" true (jbool "truncated" wake);
              let entries = jlist "entries" wake in
              check string "newest first" "threads/t1/turn-6" (jstr "path" (List.hd entries));
              check string "pinned content ref" "thread:t1#turn-6" (jstr "handle" (List.hd entries));
              check string "excerpt from request" "question 6" (jstr "excerpt" (List.hd entries));
              check string "newest is verbatim" "verbatim" (jstr "tier" (List.hd entries));
              let older = List.nth entries 1 in
              check string "older is summarised" "summary" (jstr "tier" older);
              check string "summary gist" "question 5 — answer 5" (jstr "summary" older);
              check bool "summary has no excerpt" true (Json.member_opt "excerpt" older = None);
              let wake1 =
                ok_json
                  (Service.Fake.memory_wake svc ~token:tok ~project:(Some "demo") ~cwd:None
                     ~max_lines:(Some 3) ~max_bytes:None ~verbatim_lines:(Some 0))
              in
              check string "verbatimLines=0 summarises all" "summary"
                (jstr "tier" (List.hd (jlist "entries" wake1)));
              check int "verbatimLines echoed" 0 (jint "verbatimLines" wake1);
              expect_err (Err.code_name Err.Memory_not_permitted)
                (Service.Fake.memory_wake svc ~token:(reader_token ()) ~project:(Some "demo") ~cwd:None ~max_lines:None ~max_bytes:None ~verbatim_lines:None);
              expect_err (Err.code_name Err.Unknown_project)
                (Service.Fake.memory_wake svc ~token:tok ~project:(Some "nope") ~cwd:None ~max_lines:None ~max_bytes:None ~verbatim_lines:None) );
        ] );
      ( "generations",
        [
          (
            "rebuild creates a new active generation and retires the old", `Quick, fun () ->
              let root = git_root () in
              add_doc root "docs/a.md" "# Alpha\n\nAlpha body.\n";
              add_doc root "docs/b.md" "# Beta\n\nBeta body with link [alpha](a.md).\n";
              let _rev = commit root "init" in
              let store, svc = setup_store () in
              let reg = register_demo root svc in
              let base_id = jstr "id" (jassoc "base" reg) in
              ignore (ok_json (Service.Fake.sync_library svc ~token:(admin_token ()) ~kb:"demo" ~force:true));
              let r = ok_json (Service.Fake.rebuild_generation svc ~kb:"demo" () ) in
              check string "activated" "activated" (jstr "status" r);
              check int "generation 2" 2 (jint "generation" r);
              let gens = ok_json (Store_fake.list_generations store ~base_id) in
              let statuses = List.map (fun (g : Store_sig.generation) -> g.status) gens in
              check bool "has active gen 2" true (List.exists (fun s -> s = Store_sig.Active) statuses);
              let b = ok_json (Store_fake.get_base_by_id store base_id) in
              check (option int) "active pointer" (Some 2) b.active_generation;
              let s = ok_json (Service.Fake.search_one svc ~token:(reader_token ()) ~kb:"demo" ~query:"alpha" ~limit:5 ()) in
              check bool "search works after rebuild" true (List.length (jlist "results" s) > 0) );
          (
            "graph and links work after rebuild", `Quick, fun () ->
              let root = git_root () in
              add_doc root "docs/a.md" "---\ntype: doc\ntitle: Alpha\n---\n# Alpha\n\nSee [beta](b.md).\n";
              add_doc root "docs/b.md" "---\ntype: doc\ntitle: Beta\n---\n# Beta\n\nBody.\n";
              let _rev = commit root "init" in
              let _store, svc = setup_store () in
              let _ = register_demo root svc in
              ignore (ok_json (Service.Fake.sync_library svc ~token:(admin_token ()) ~kb:"demo" ~force:true));
              let l = ok_json (Service.Fake.links svc ~token:(reader_token ()) ~kb:"demo" ~path:"a.md" ~resolve:true) in
              check bool "links found" true (List.length (jlist "links" l) >= 1);
              let bl = ok_json (Service.Fake.backlinks svc ~token:(reader_token ()) ~kb:"demo" ~path:"b.md" ~limit:None) in
              check bool "backlink from a" true (List.length (jlist "backlinks" bl) >= 1);
              let g = ok_json (Service.Fake.graph svc ~token:(reader_token ()) ~kb:"demo" ~type_:None) in
              check bool "concepts exist" true (List.length (jlist "concepts" g) >= 1);
              let d = ok_json (Service.Fake.discovery svc ~token:(reader_token ()) ~kb:"demo" ~refresh:false ~reindex:false) in
              check string "discovery status" "ready" (jstr "status" d);
              let disc = jassoc "discovery" d in
              (match Json.member_opt "catalog" disc with
              | Some (`List []) ->
                  check (option bool) "empty snapshot is marked" (Some true) (Json.bool_opt "empty" disc);
                  check bool "emptyReason names the fallback" true
                    (match Json.string_opt "emptyReason" disc with
                    | Some m -> String.length m > 20
                    | None -> false)
              | _ -> ()) );
        ] );
      ( "jobs",
        [
          (
            "enqueue, claim, complete and dedupe", `Quick, fun () ->
              let root = git_root () in
              add_doc root "docs/a.md" "# Alpha\n\nbody.\n";
              let _rev = commit root "init" in
              let store, svc = setup_store () in
              let reg = register_demo root svc in
              let base_id = jstr "id" (jassoc "base" reg) in
              let j = ok_json (Service.Fake.enqueue_rebuild svc ~token:(admin_token ()) ~kb:"demo" ~extractor_version:None ~reason:None) in
              check string "kind rebuild" "rebuild" (jstr "kind" j);
              let job_id = match j with `Assoc l -> (match List.assoc_opt "jobId" l with Some (`Intlit s) -> Int64.of_string s | _ -> 0L) | _ -> 0L in
              check bool "job id" true (job_id > 0L);
              let claimed = ok_json (Store_fake.claim_job store ~owner:"idx" ~lease_seconds:120) in
              (match claimed with Some jb -> check string "claimed kind" "rebuild" (Jobs.string_of_kind jb.kind) | None -> failwith "no job");
              let claimed2 = ok_json (Store_fake.claim_job store ~owner:"idx2" ~lease_seconds:120) in
              check bool "second claim none" true (claimed2 = None);
              let job = match claimed with Some jb -> jb | None -> assert false in
              let _ = ok_json (Store_fake.heartbeat_job store ~id:job.id ~owner:"idx" ~lease_seconds:120 ~progress:None) in
              let _ = ok_json (Store_fake.complete_job store ~id:job.id ~owner:"idx" ~result:(`Assoc [])) in
              let _ = base_id in
              () );
          (
            "service run_job executes a rebuild", `Quick, fun () ->
              let root = git_root () in
              add_doc root "docs/a.md" "# Alpha\n\nAlpha body.\n";
              let _rev = commit root "init" in
              let store, svc = setup_store () in
              let _ = register_demo root svc in
              ignore (ok_json (Service.Fake.sync_library svc ~token:(admin_token ()) ~kb:"demo" ~force:true));
              ignore (ok_json (Service.Fake.enqueue_rebuild svc ~token:(admin_token ()) ~kb:"demo" ~extractor_version:None ~reason:None));
              let job = match ok_json (Store_fake.claim_job store ~owner:"idx" ~lease_seconds:120) with Some j -> j | None -> failwith "no job" in
              (match Service.Fake.run_job svc job () with
              | Ok (Jobs.Done j) -> check string "activated" "activated" (jstr "status" j)
              | Ok (Jobs.Deferred _) -> failwith "unexpected deferral"
              | Error e -> failwith e.Err.message);
              () );
          (
            "indexer run_once completes a job", `Quick, fun () ->
              let root = git_root () in
              add_doc root "docs/a.md" "# Alpha\n\nAlpha body.\n";
              let _rev = commit root "init" in
              let store, svc = setup_store () in
              let _ = register_demo root svc in
              ignore (ok_json (Service.Fake.sync_library svc ~token:(admin_token ()) ~kb:"demo" ~force:true));
              ignore (ok_json (Service.Fake.enqueue_rebuild svc ~token:(admin_token ()) ~kb:"demo" ~extractor_version:None ~reason:None));
              let r = ok_json (Indexer.run_once (module Store_fake) store ~owner:"idx" ~clock:(fun () -> 1000.) ~sleep:(fun _ -> ()) ~execute:(fun j -> Service.Fake.run_job svc j ()) ()) in
              check bool "ran one job" true (r <> None);
              let counts = ok_json (Store_fake.job_counts store) in
              check int "succeeded count" 1 (List.assoc_opt "succeeded" counts |> Option.value ~default:0) );
        ] );
      ( "tokens",
        [
          (
            "mint, verify and revoke", `Quick, fun () ->
              let store, svc = setup_store () in
              ignore (Store_fake.upsert_principal store { principal_id = "human:alice"; kind = Store_sig.Human; unix_uid = None; agentos_agent_id = None; role = Some "admin" });
              let raw, tok = Token.mint ~principal_id:"human:alice" ~capabilities:[ Store_sig.Read ] () in
              ignore (ok_json (Store_fake.insert_token store tok));
              check bool "format" true (Token.is_token_format raw);
              let verified = ok_json (Token.verify (module Store_fake) store raw) in
              check string "verified principal" "human:alice" verified.principal_id;
              let _ = ok_json (Service.revoke_token (module Store_fake) store ~token:(admin_token ()) ~token_id:tok.token_id) in
              expect_err (Err.code_name Err.Key_revoked) (Token.verify (module Store_fake) store raw);
              let j = ok_json (Service.mint_token (module Store_fake) store ~token:(admin_token ()) ~principal_id:"human:alice" ~capabilities:[ Store_sig.Read ] ~project_scope:None ~memory_owner:None ~expires_at:None) in
              check bool "minted token prefix" true (String.length (jstr "token" j) > 6);
              let _ = svc in
              () );
        ] );
    ]
