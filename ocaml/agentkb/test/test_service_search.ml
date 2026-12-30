(* Search semantics tests: ranking ladder, echo demotion, search_all round-robin. *)

open Agentkb

let cfg = Config.default ()

let ok = function Ok x -> x | Error e -> failwith (Printf.sprintf "%s: %s" (Err.code_name e.Err.code) e.Err.message)
let jstr k j = Option.value (Json.string_opt k j) ~default:""
let jint k j = Option.value (Json.int_opt k j) ~default:(-1)
let jlist k j = Option.value (Json.list_opt k j) ~default:[]

let admin : Store_sig.token =
  { token_id = "a"; token_hash = ""; principal_id = "human:a"; capabilities = [ Store_sig.Admin; Store_sig.Memory; Store_sig.Read ]; project_scope = None; memory_owner = Some "human:a"; expires_at = None; revoked_at = None }

let make_base store svc name docs =
  let root = Filename.concat (Filename.get_temp_dir_name ()) (Printf.sprintf "agentkb-s-%s" (Ids.random_hex 5)) in
  Unix.mkdir root 0o755;
  ignore (Sys.command (Printf.sprintf "git -C %s init -q && git -C %s config user.email t@e && git -C %s config user.name T" root root root));
  List.iter (fun (path, content) ->
      let full = Filename.concat root path in
      let rec mk p = if not (Sys.file_exists p) then (mk (Filename.dirname p); Unix.mkdir p 0o755) in
      mk (Filename.dirname full);
      let oc = open_out full in output_string oc content; close_out oc) docs;
  ignore (Sys.command (Printf.sprintf "git -C %s add -A && git -C %s commit -qm init" root root));
  ignore (ok (Service.Fake.register_project svc ~token:admin ~root ~name:(Some name) ~ref_:(Some "HEAD") ~path:(Some "docs") ~description:None));
  ignore (ok (Service.Fake.sync_library svc ~token:admin ~kb:name ~force:true));
  ignore store

let () =
  let open Alcotest in
  run "service_search"
    [
      ( "search",
        [
          (
            "title prefix ranks before body matches", `Quick, fun () ->
              let store = Store_fake.create () in
              let svc = Service.Fake.make ~store ~config:cfg ~now:(fun () -> 1000.) () in
              make_base store svc "demo"
                [ ("docs/compiler.md", "# Compiler\n\nA compiler turns code into programs.\n");
                  ("docs/other.md", "# Other\n\nWe discuss compilers here.\n") ];
              let r = ok (Service.Fake.search_one svc ~token:admin ~kb:"demo" ~query:"compiler" ~limit:10 ()) in
              let results = jlist "results" r in
              check bool "has results" true (results <> []);
              let first = List.hd results in
              check string "title match first" "compiler.md" (jstr "path" first);
              check bool "backend is bm25 or lexical" true (let b = jstr "backend" r in b = "bm25" || b = "lexical") );
          (
            "search_all round-robins between bases", `Quick, fun () ->
              let store = Store_fake.create () in
              let svc = Service.Fake.make ~store ~config:cfg ~now:(fun () -> 1000.) () in
              make_base store svc "one" [ ("docs/a.md", "# Alpha\n\nalpha alpha alpha one.\n"); ("docs/b.md", "# Alpha two\n\nalpha alpha.\n") ];
              make_base store svc "two" [ ("docs/c.md", "# Alpha three\n\nalpha.\n") ];
              let r = ok (Service.Fake.search_all svc ~token:admin ~query:"alpha" ~limit:3 ~per_kb_limit:5 ~boundary_type:None ~source_mode:None ()) in
              let groups = jlist "groups" r in
              check int "two groups" 2 (List.length groups);
              check int "total capped" 3 (jint "total" r);
              let first_bases = List.map (fun g -> jstr "name" (match Json.member_opt "knowledgeBase" g with Some kb -> kb | None -> `Assoc [])) groups in
              check int "both searched" 2 (List.length first_bases) );
          (
            "echo demotion pushes the echoing document last", `Quick, fun () ->
              let store = Store_fake.create () in
              let svc = Service.Fake.make ~store ~config:cfg ~now:(fun () -> 1000.) () in
              make_base store svc "demo"
                [ ("docs/echo.md", "# Echo\n\nWhat is the compiler pipeline here\n");
                  ("docs/answer.md", "# Answer\n\nThe compiler pipeline has stages; a compiler pipeline is discussed.\n") ];
              let r = ok (Service.Fake.search_one svc ~token:admin ~kb:"demo" ~query:"what is the compiler pipeline here" ~limit:10 ()) in
              let results = jlist "results" r in
              check bool "has results" true (List.length results >= 2);
              let last = List.nth results (List.length results - 1) in
              check string "echo last" "echo.md" (jstr "path" last) );
          (
            "empty query is rejected", `Quick, fun () ->
              let store = Store_fake.create () in
              let svc = Service.Fake.make ~store ~config:cfg ~now:(fun () -> 1000.) () in
              match Service.Fake.search_one svc ~token:admin ~kb:"demo" ~query:"  " ~limit:5 () with
              | Error { Err.code = Err.Invalid_argument _; _ } -> ()
              | _ -> failwith "expected Invalid_argument" );
        ] );
    ]
