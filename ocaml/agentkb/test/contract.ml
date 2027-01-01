(* Shared store contract suite: every Store_sig.S operation, run over
   Store_fake by test_contract.ml and over Store_pg by test_live_pg.ml. *)

open Agentkb
open Agentkb.Store_sig

module type HARNESS = sig
  include Store_sig.S

  (** A fresh, empty store (migrated for PostgreSQL; a new fake for the
      fake). Each test gets its own. *)
  val fresh : unit -> t
end

let fail msg = Alcotest.fail msg
let expect_ok = function Ok v -> v | Error e -> fail ("unexpected error: " ^ Err.code_name e.Err.code ^ ": " ^ e.Err.message)

let expect_err (f : Err.code -> bool) (what : string) = function
  | Ok _ -> fail ("expected error " ^ what ^ ", got Ok")
  | Error e ->
      if not (f e.Err.code) then fail (Printf.sprintf "expected %s, got %s: %s" what (Err.code_name e.Err.code) e.Err.message)

let expect_err_code code = expect_err (fun c -> c = code) (Err.code_name code)
let check_bool = Alcotest.(check bool)
let check_string = Alcotest.(check string)
let check_int = Alcotest.(check int)
let check_float = Alcotest.(check (float 1e-3))
let check_str_list = Alcotest.(check (list string))
let check_json = Alcotest.(check (of_pp (fun fmt j -> Format.pp_print_string fmt (Yojson.Safe.to_string j))))

let uuid (n : int) : string = Printf.sprintf "00000000-0000-4000-8000-%012x" n

let sample_page ?(title = "Index") ?(content = "alpha beta gamma") path : page =
  {
    path;
    title;
    content;
    content_hash = "sha256:" ^ Digestif.SHA256.(to_hex (digest_string (path ^ content)));
    metadata = `Assoc [ ("source", `String path) ];
  }

let sample_base ?(id = uuid 100) ?(class_ = Library) ?(project_id = None) ?(owner_principal = None)
    ?(source_mode = "git") ?(boundary_type = "shared") name : base =
  {
    id;
    name;
    class_;
    project_id;
    owner_principal;
    source_mode;
    boundary_type;
    source_config = `Assoc [ ("ref", `String "main") ];
    source_last_revision = None;
    source_status = "pending";
    active_generation = None;
    created_at = 0.;
    removed_at = None;
  }

let sample_generation ?(status = Building) ?(source_revision = Some "rev1") ~base_id n : generation =
  {
    base_id;
    generation = n;
    status;
    extractor_version = "rake-v2";
    processor_version = "hypertext-v1";
    config_hash = "cfg1";
    source_revision;
    service_version = Version.service_version;
    content_root = None;
    counts = `Assoc [];
    validation = None;
    started_at = None;
    completed_at = None;
    activated_at = None;
    retired_at = None;
  }

let all_job_kinds = [ Rebuild; Retire; Memory_sync; Sync ]

module Suite (H : HARNESS) = struct
  (* [S] is the store as the contract sees it: only Store_sig.S operations. *)
  module S : Store_sig.S with type t = H.t = H

  let with_store f =
    let st = H.fresh () in
    Fun.protect ~finally:(fun () -> S.close st) (fun () -> f st)

  let project1 () : project =
    {
      id = uuid 1;
      slug = "alpha";
      root_path = "/home/x/alpha";
      git_common_dir = Some "/home/x/alpha/.git";
      default_branch = Some "main";
      docs_path = Some "docs";
      whole_repo = false;
      owner_principal = "human:x";
      removed_at = None;
    }

  let t_migrate () =
    with_store (fun st ->
        check_int "stamped" Version.schema_version (expect_ok (S.migrate st));
        check_int "schema version" Version.schema_version (expect_ok (S.schema_version st));
        check_int "re-migrate" Version.schema_version (expect_ok (S.migrate st));
        check_int "still stamped" Version.schema_version (expect_ok (S.schema_version st)))

  let t_projects () =
    with_store (fun st ->
        let p = project1 () in
        let added = expect_ok (S.add_project st p) in
        check_string "id" p.id added.id;
        check_string "slug" "alpha" added.slug;
        check_bool "whole_repo" false added.whole_repo;
        check_string "get by slug" "alpha" (expect_ok (S.get_project st "alpha")).slug;
        check_string "get by id" "alpha" (expect_ok (S.get_project st p.id)).slug;
        expect_err_code Err.Conflict (S.add_project st { p with id = uuid 2 });
        let p2 = { p with id = uuid 3; slug = "beta"; root_path = "/home/x/beta"; whole_repo = true } in
        ignore (expect_ok (S.add_project st p2));
        let all = expect_ok (S.list_projects st) in
        check_str_list "list" [ "alpha"; "beta" ] (List.map (fun x -> x.slug) all);
        expect_err_code Err.Unknown_project (S.get_project st "nope");
        let removed = expect_ok (S.remove_project st "beta") in
        check_bool "removed_at set" true (removed.removed_at <> None);
        check_bool "get after remove" true ((expect_ok (S.get_project st "beta")).removed_at <> None))

  let t_bases () =
    with_store (fun st ->
        (* knowledge_bases.project_id references knowledge_project *)
        let proj : project =
          { id = uuid 1; slug = "alpha"; root_path = "/home/x/alpha"; git_common_dir = None; default_branch = None;
            docs_path = None; whole_repo = false; owner_principal = "human:x"; removed_at = None }
        in
        ignore (expect_ok (S.add_project st proj));
        let b = sample_base ~id:(uuid 10) ~project_id:(Some (uuid 1)) ~owner_principal:(Some "human:x") "alpha" in
        let b1 = expect_ok (S.ensure_base st b) in
        check_string "name" "alpha" b1.name;
        check_bool "class" true (b1.class_ = Library);
        check_bool "project" true (b1.project_id = Some (uuid 1));
        check_bool "owner" true (b1.owner_principal = Some "human:x");
        let b2 = expect_ok (S.ensure_base st { b with id = uuid 11 }) in
        check_string "same id" b.id b2.id;
        check_int "one base" 1 (List.length (expect_ok (S.list_bases st)));
        check_string "by name" b.id (expect_ok (S.get_base st "alpha")).id;
        check_string "by id" "alpha" (expect_ok (S.get_base_by_id st b.id)).name;
        expect_err_code Err.Unknown_base (S.get_base st "missing");
        expect_err_code Err.Unknown_base (S.get_base_by_id st (uuid 999));
        let m =
          sample_base ~id:(uuid 12) ~class_:Memory ~source_mode:"session" ~boundary_type:"personal"
            ~owner_principal:(Some "human:x") "alpha-sessions"
        in
        let m1 = expect_ok (S.ensure_base st m) in
        check_bool "memory class" true (m1.class_ = Memory);
        check_string "source_mode" "session" m1.source_mode;
        check_string "boundary" "personal" m1.boundary_type;
        expect_ok (S.set_active_generation st ~base_id:b.id 1);
        check_bool "active" true ((expect_ok (S.get_base st "alpha")).active_generation = Some 1);
        expect_ok (S.set_source_revision st ~base_id:b.id "abc123");
        check_bool "revision" true ((expect_ok (S.get_base st "alpha")).source_last_revision = Some "abc123");
        expect_ok (S.mark_source_synced st ~base_id:m1.id);
        check_bool "memory source synced" true ((expect_ok (S.get_base st "alpha-sessions")).source_status = "synced");
        check_bool "memory revision stays null" true ((expect_ok (S.get_base st "alpha-sessions")).source_last_revision = None);
        let retired = expect_ok (S.remove_base st "alpha-sessions") in
        check_bool "removed_at set" true (retired.removed_at <> None);
        check_string "source removed" "removed" retired.source_status;
        let retired_by_id = expect_ok (S.remove_base st b.id) in
        check_bool "removed by id" true (retired_by_id.removed_at <> None);
        expect_err_code Err.Unknown_base (S.remove_base st "missing");
        expect_err_code Err.Unknown_base (S.set_active_generation st ~base_id:(uuid 998) 1))

  let t_generations () =
    with_store (fun st ->
        let b = sample_base ~id:(uuid 20) "alpha" in
        ignore (expect_ok (S.ensure_base st b));
        let g1 = expect_ok (S.create_generation st (sample_generation ~status:Building ~base_id:b.id 1)) in
        check_bool "building" true (g1.status = Building);
        check_string "service version" Version.service_version g1.service_version;
        (* the same generation number cannot be created twice *)
        expect_err_code Err.Conflict (S.create_generation st (sample_generation ~status:Building ~base_id:b.id 1));
        expect_ok
          (S.update_generation st ~base_id:b.id 1 ~status:Validating ~counts:(Some (`Assoc [ ("pages", `Int 3) ]))
             ~validation:(Some (`Assoc [ ("ok", `Bool true) ])) ~content_root:(Some "root-a") ~source_revision:None);
        let gv = expect_ok (S.get_generation st ~base_id:b.id 1) in
        check_bool "validating" true (gv.status = Validating);
        check_json "counts" (`Assoc [ ("pages", `Int 3) ]) gv.counts;
        check_json "validation" (`Assoc [ ("ok", `Bool true) ]) (Option.value ~default:`Null gv.validation);
        check_bool "content_root" true (gv.content_root = Some "root-a");
        check_bool "source_revision kept" true (gv.source_revision = Some "rev1");
        expect_ok
          (S.update_generation st ~base_id:b.id 1 ~status:Validating ~counts:None ~validation:None ~content_root:None
             ~source_revision:(Some "rev1"));
        let gv2 = expect_ok (S.get_generation st ~base_id:b.id 1) in
        check_json "counts kept" (`Assoc [ ("pages", `Int 3) ]) gv2.counts;
        expect_ok (S.set_active_generation st ~base_id:b.id 0);
        ignore (expect_ok (S.create_generation st (sample_generation ~status:Building ~source_revision:(Some "rev2") ~base_id:b.id 2)));
        (* creating a generation does not change other generations' status;
           the rebuild flow marks a stale build failed itself *)
        check_bool "g1 still validating" true ((expect_ok (S.get_generation st ~base_id:b.id 1)).status = Validating);
        expect_ok
          (S.update_generation st ~base_id:b.id 1 ~status:Failed ~counts:None ~validation:None ~content_root:None
             ~source_revision:None);
        check_bool "g1 failed" true ((expect_ok (S.get_generation st ~base_id:b.id 1)).status = Failed);
        expect_ok
          (S.update_generation st ~base_id:b.id 2 ~status:Validating ~counts:None ~validation:None ~content_root:None
             ~source_revision:None);
        let e =
          match S.swap_generation st ~base_id:b.id ~new_generation:2 ~expected_active:(Some 1)
                  ~expected_revision:(Some "rev2") with
          | Ok () -> fail "swap should be refused"
          | Error e -> e
        in
        check_bool "conflict" true (e.Err.code = Err.Conflict);
        check_bool "stale message" true (String.starts_with ~prefix:"stale" e.Err.message);
        let e2 =
          match S.swap_generation st ~base_id:b.id ~new_generation:2 ~expected_active:(Some 0)
                  ~expected_revision:(Some "other") with
          | Ok () -> fail "swap should be refused"
          | Error e -> e
        in
        check_bool "conflict2" true (e2.Err.code = Err.Conflict);
        ignore (expect_ok (S.create_generation st (sample_generation ~status:Building ~source_revision:(Some "rev3") ~base_id:b.id 3)));
        expect_err_code Err.Conflict
          (S.swap_generation st ~base_id:b.id ~new_generation:3 ~expected_active:(Some 0) ~expected_revision:(Some "rev2"));
        expect_ok (S.set_source_revision st ~base_id:b.id "rev2");
        expect_ok
          (S.swap_generation st ~base_id:b.id ~new_generation:2 ~expected_active:(Some 0) ~expected_revision:(Some "rev2"));
        check_bool "active gen" true ((expect_ok (S.get_base st "alpha")).active_generation = Some 2);
        check_bool "g2 active" true ((expect_ok (S.get_generation st ~base_id:b.id 2)).status = Active);
        (* gen 3 is still building (stale): the schema allows one building
           generation per base, so the caller fails it before creating gen 4 *)
        check_bool "g3 building" true ((expect_ok (S.get_generation st ~base_id:b.id 3)).status = Building);
        expect_err_code Err.Conflict
          (S.create_generation st (sample_generation ~status:Building ~source_revision:(Some "rev3") ~base_id:b.id 4));
        expect_ok
          (S.update_generation st ~base_id:b.id 3 ~status:Failed ~counts:None ~validation:None ~content_root:None
             ~source_revision:None);
        check_bool "g3 failed" true ((expect_ok (S.get_generation st ~base_id:b.id 3)).status = Failed);
        ignore (expect_ok (S.create_generation st (sample_generation ~status:Building ~source_revision:(Some "rev3") ~base_id:b.id 4)));
        expect_ok
          (S.update_generation st ~base_id:b.id 4 ~status:Validating ~counts:None ~validation:None ~content_root:None
             ~source_revision:None);
        expect_ok (S.set_source_revision st ~base_id:b.id "rev3");
        expect_ok
          (S.swap_generation st ~base_id:b.id ~new_generation:4 ~expected_active:(Some 2) ~expected_revision:(Some "rev3"));
        let g2' = expect_ok (S.get_generation st ~base_id:b.id 2) in
        check_bool "g2 retired" true (g2'.status = Retired);
        check_bool "g2 retired_at" true (g2'.retired_at <> None);
        let g4' = expect_ok (S.get_generation st ~base_id:b.id 4) in
        check_bool "g4 active" true (g4'.status = Active);
        check_bool "g4 activated_at" true (g4'.activated_at <> None);
        let gens = expect_ok (S.list_generations st ~base_id:b.id) in
        check_str_list "generations" [ "1"; "2"; "3"; "4" ] (List.map (fun g -> string_of_int g.generation) gens);
        expect_err_code Err.Conflict (S.delete_generation st ~base_id:b.id 4);
        expect_err_code Err.Conflict (S.drop_generation_rows st ~base_id:b.id 4 ~limit:10);
        expect_ok (S.delete_generation st ~base_id:b.id 1);
        expect_err_code Err.Not_found (S.get_generation st ~base_id:b.id 1);
        expect_err_code Err.Not_found (S.delete_generation st ~base_id:b.id 1))

  let t_docs () =
    with_store (fun st ->
        let b = sample_base ~id:(uuid 21) "alpha" in
        ignore (expect_ok (S.ensure_base st b));
        ignore (expect_ok (S.create_generation st (sample_generation ~status:Active ~base_id:b.id 1)));
        let p1 = sample_page "a.md" ~title:"Alpha" ~content:"alpha one" in
        let p2 = sample_page "dir/b.md" ~title:"Beta" ~content:"beta two" in
        expect_ok (S.upsert_page st ~base_id:b.id ~generation:1 p1);
        expect_ok (S.upsert_page st ~base_id:b.id ~generation:1 p2);
        expect_ok (S.upsert_page st ~base_id:b.id ~generation:1 { p1 with content = "alpha changed" });
        let d = expect_ok (S.get_doc st ~base_id:b.id ~generation:1 ~area:"pages" ~path:"a.md") in
        check_string "content" "alpha changed" d.content;
        check_string "area" "pages" d.area;
        let t : turn_doc =
          { path = "threads/t1/turn-1"; title = "Turn 1"; content = "## Request\n\nhi\n"; content_hash = "sha256:turn"; metadata = `Assoc [ ("threadId", `String "t1") ] }
        in
        expect_ok (S.upsert_turn st ~base_id:b.id ~generation:1 t);
        check_string "turn" "turns" (expect_ok (S.get_doc st ~base_id:b.id ~generation:1 ~area:"turns" ~path:"threads/t1/turn-1")).area;
        expect_err_code Err.Not_found (S.get_doc st ~base_id:b.id ~generation:1 ~area:"pages" ~path:"threads/t1/turn-1");
        check_int "page count" 2 (expect_ok (S.page_count st ~base_id:b.id ~generation:1));
        check_str_list "paths" [ "a.md"; "dir/b.md"; "threads/t1/turn-1" ] (expect_ok (S.list_paths st ~base_id:b.id ~generation:1));
        check_str_list "under dir" [ "dir/b.md" ]
          (List.map (fun (d : search_doc) -> d.path) (expect_ok (S.list_docs_under st ~base_id:b.id ~generation:1 ~area:"pages" ~prefix:"dir")));
        check_str_list "under dir with trailing slash" [ "dir/b.md" ]
          (List.map (fun (d : search_doc) -> d.path) (expect_ok (S.list_docs_under st ~base_id:b.id ~generation:1 ~area:"pages" ~prefix:"dir/")));
        check_str_list "turn under thread prefix with trailing slash" [ "threads/t1/turn-1" ]
          (List.map (fun (d : search_doc) -> d.path) (expect_ok (S.list_docs_under st ~base_id:b.id ~generation:1 ~area:"turns" ~prefix:"threads/t1/")));
        check_str_list "partial segment prefix with trailing slash does not overmatch" []
          (List.map (fun (d : search_doc) -> d.path) (expect_ok (S.list_docs_under st ~base_id:b.id ~generation:1 ~area:"turns" ~prefix:"threads/t/")));
        check_str_list "under all" [ "a.md"; "dir/b.md" ]
          (List.map (fun (d : search_doc) -> d.path) (expect_ok (S.list_docs_under st ~base_id:b.id ~generation:1 ~area:"pages" ~prefix:"")));
        expect_ok (S.delete_path st ~base_id:b.id ~generation:1 ~path:"a.md");
        expect_err_code Err.Not_found (S.get_doc st ~base_id:b.id ~generation:1 ~area:"pages" ~path:"a.md");
        check_int "page count after delete" 1 (expect_ok (S.page_count st ~base_id:b.id ~generation:1));
        ignore (expect_ok (S.create_generation st (sample_generation ~status:Building ~base_id:b.id 2)));
        check_int "gen2 empty" 0 (expect_ok (S.page_count st ~base_id:b.id ~generation:2));
        expect_ok (S.upsert_page st ~base_id:b.id ~generation:2 (sample_page "x.md"));
        let n = expect_ok (S.drop_generation_rows st ~base_id:b.id 2 ~limit:10) in
        check_int "dropped" 1 n;
        check_int "gen2 empty after drop" 0 (expect_ok (S.page_count st ~base_id:b.id ~generation:2));
        expect_err_code Err.Unknown_kind (S.get_doc st ~base_id:b.id ~generation:1 ~area:"bogus" ~path:"x"))

  let t_concepts () =
    with_store (fun st ->
        let b = sample_base ~id:(uuid 22) "alpha" in
        ignore (expect_ok (S.ensure_base st b));
        let c1 : concept =
          {
            concept_id = "c1";
            path = "a.md";
            type_ = "decision";
            title = "A";
            description = Some "first";
            resource = None;
            tags = [ "x"; "y" ];
            frontmatter = `Assoc [ ("type", `String "decision") ];
            body = "body a";
            content_hash = "sha256:a";
          }
        in
        let c2 = { c1 with concept_id = "c2"; path = "b.md"; title = "B"; tags = []; description = None } in
        let e1 : edge =
          {
            source_concept_id = "c1";
            source_path = "a.md";
            edge_type = "depends_on";
            target_concept_id = Some "c2";
            target_path = Some "b.md";
            target_resource = None;
            label = Some "uses";
            metadata = `Assoc [];
          }
        in
        expect_ok (S.replace_concepts st ~base_id:b.id ~generation:1 ~concepts:[ c1; c2 ] ~edges:[ e1 ]);
        let cs = expect_ok (S.list_concepts st ~base_id:b.id ~generation:1) in
        check_int "concepts" 2 (List.length cs);
        let c1' = List.find (fun (c : concept) -> c.concept_id = "c1") cs in
        check_str_list "tags" [ "x"; "y" ] c1'.tags;
        check_json "frontmatter" c1.frontmatter c1'.frontmatter;
        check_bool "description" true (c1'.description = Some "first");
        let es = expect_ok (S.list_edges st ~base_id:b.id ~generation:1) in
        check_int "edges" 1 (List.length es);
        check_bool "edge target" true ((List.hd es).target_concept_id = Some "c2");
        expect_ok (S.replace_concepts st ~base_id:b.id ~generation:1 ~concepts:[ c2 ] ~edges:[]);
        check_int "replaced concepts" 1 (List.length (expect_ok (S.list_concepts st ~base_id:b.id ~generation:1)));
        check_int "replaced edges" 0 (List.length (expect_ok (S.list_edges st ~base_id:b.id ~generation:1))))

  let link ?(resolved_exists = true) ?(resolved_anchor_exists = true) ~ordinal source_path target_path : link =
    {
      source_path;
      ordinal;
      kind = "markdown_link";
      raw = "[x](" ^ Option.value ~default:"?" target_path ^ ")";
      label = Some "x";
      target = target_path;
      target_knowledge_base = None;
      target_path;
      target_ref = None;
      anchor = None;
      line = 3;
      context = Some "see [x]";
      resolved_exists;
      resolved_anchor_exists;
    }

  let t_hypertext () =
    with_store (fun st ->
        let b = sample_base ~id:(uuid 23) "alpha" in
        ignore (expect_ok (S.ensure_base st b));
        let doc : hypertext_doc =
          {
            path = "a.md";
            processor_version = "hypertext-v1";
            title = "A";
            content_hash = "sha256:a";
            byte_length = 100;
            word_count = 20;
            heading_count = 2;
            headings = `List [ `Assoc [ ("level", `Int 1); ("text", `String "A"); ("anchor", `String "a") ] ];
          }
        in
        let docs = [ doc; { doc with path = "b.md"; title = "B" } ] in
        let links =
          [
            link ~ordinal:0 "a.md" (Some "b.md");
            link ~ordinal:1 "a.md" (Some "missing.md") ~resolved_exists:false ~resolved_anchor_exists:false;
            link ~ordinal:0 "b.md" (Some "a.md");
          ]
        in
        expect_ok (S.replace_hypertext st ~base_id:b.id ~generation:1 ~docs ~links);
        let hd = expect_ok (S.list_hypertext_docs st ~base_id:b.id ~generation:1) in
        check_int "docs" 2 (List.length hd);
        let hdoc = List.find (fun (h : hypertext_doc) -> h.path = "a.md") hd in
        check_int "heading count" 2 hdoc.heading_count;
        (* jsonb reorders object keys; compare the decoded JSON, not the text *)
        check_bool "headings" true (Yojson.Safe.equal doc.headings hdoc.headings);
        let from_a = expect_ok (S.list_links_from st ~base_id:b.id ~generation:1 ~path:"a.md") in
        check_int "links from a" 2 (List.length from_a);
        check_str_list "ordinals" [ "0"; "1" ] (List.map (fun (l : link) -> string_of_int l.ordinal) from_a);
        let to_a = expect_ok (S.list_links_to st ~base_id:b.id ~generation:1 ~target_path:"a.md") in
        check_int "links to a" 1 (List.length to_a);
        check_string "from b" "b.md" (List.hd to_a).source_path;
        let unresolved = expect_ok (S.list_unresolved_links st ~base_id:b.id ~generation:1) in
        check_int "unresolved" 1 (List.length unresolved);
        check_bool "unresolved target" true ((List.hd unresolved).target_path = Some "missing.md");
        check_bool "unresolved flag" false (List.hd unresolved).resolved_exists;
        expect_ok (S.replace_hypertext st ~base_id:b.id ~generation:1 ~docs:[] ~links:[]);
        check_int "cleared" 0 (List.length (expect_ok (S.list_hypertext_docs st ~base_id:b.id ~generation:1)));
        check_int "cleared links" 0 (List.length (expect_ok (S.list_unresolved_links st ~base_id:b.id ~generation:1))))

  let t_phrases_snapshot () =
    with_store (fun st ->
        let b = sample_base ~id:(uuid 24) "alpha" in
        ignore (expect_ok (S.ensure_base st b));
        let ph : phrase_candidate =
          {
            path = "a.md";
            content_hash = "sha256:a";
            extractor_version = "rake-v2";
            phrase = "Knowledge Base";
            normalized_phrase = "knowledge base";
            concept_key = "kb";
            score = 1.5;
            frequency = 3;
            word_count = 2;
          }
        in
        let ph2 = { ph with phrase = "Search Index"; normalized_phrase = "search index"; concept_key = "si"; score = 0.25 } in
        expect_ok (S.replace_phrases st ~base_id:b.id ~generation:1 ~extractor_version:"rake-v2" ~path:"a.md" [ ph; ph2 ]);
        expect_ok (S.replace_phrases st ~base_id:b.id ~generation:1 ~extractor_version:"rake-v2" ~path:"a.md" [ ph2 ]);
        let l = expect_ok (S.list_phrases st ~base_id:b.id ~generation:1 ~extractor_version:"rake-v2") in
        check_int "phrases" 1 (List.length l);
        check_float "score" 0.25 (List.hd l).score;
        check_int "frequency" 3 (List.hd l).frequency;
        check_int "other extractor" 0
          (List.length (expect_ok (S.list_phrases st ~base_id:b.id ~generation:1 ~extractor_version:"rake-v1")));
        check_bool "no snapshot" true (expect_ok (S.get_snapshot st ~base_id:b.id ~generation:1) = None);
        let s : snapshot =
          {
            extractor_version = "rake-v2";
            config_hash = "cfg1";
            content_revision = Some "rev1";
            status = "ready";
            catalog = `List [ `Assoc [ ("id", `String "c1") ] ];
            top_concepts = `List [];
            concept_map = `Assoc [ ("concepts", `List []); ("edges", `List []) ];
            clusters = `List [];
            entrypoints = `List [ `Assoc [ ("path", `String "a.md") ] ];
          }
        in
        expect_ok (S.put_snapshot st ~base_id:b.id ~generation:1 s);
        let s' = Option.get (expect_ok (S.get_snapshot st ~base_id:b.id ~generation:1)) in
        check_string "status" "ready" s'.status;
        check_json "catalog" s.catalog s'.catalog;
        check_json "entrypoints" s.entrypoints s'.entrypoints;
        expect_ok (S.put_snapshot st ~base_id:b.id ~generation:1 { s with status = "building"; catalog = `List [] });
        let s'' = Option.get (expect_ok (S.get_snapshot st ~base_id:b.id ~generation:1)) in
        check_string "updated status" "building" s''.status;
        check_json "updated catalog" (`List []) s''.catalog)

  let t_ledger () =
    with_store (fun st ->
        let b = sample_base ~id:(uuid 25) "alpha" in
        ignore (expect_ok (S.ensure_base st b));
        let row : ledger_row =
          {
            address = "sha256:" ^ String.make 64 'a';
            knowledge_base = "alpha";
            path = "a.md";
            anchor = None;
            unit = "page";
            first_revision = Some "rev1";
            last_revision = Some "rev1";
            git_object = Some "blob1";
            first_seen_at = 1000.;
            last_seen_at = 1000.;
          }
        in
        expect_ok (S.record_ledger st row);
        let rows = expect_ok (S.lookup_ledger st ~address:row.address) in
        check_int "ledger rows" 1 (List.length rows);
        let r = List.hd rows in
        check_string "unit" "page" r.unit;
        check_bool "anchor none" true (r.anchor = None);
        check_bool "first revision" true (r.first_revision = Some "rev1");
        check_float "first seen" 1000. r.first_seen_at;
        expect_ok
          (S.record_ledger st { row with first_revision = Some "rev2"; last_revision = Some "rev2"; last_seen_at = 2000.; first_seen_at = 2000. });
        let r2 = List.hd (expect_ok (S.lookup_ledger st ~address:row.address)) in
        check_bool "last revision" true (r2.last_revision = Some "rev2");
        check_float "first seen kept" 1000. r2.first_seen_at;
        check_float "last seen" 2000. r2.last_seen_at;
        let row_a = { row with anchor = Some "sec"; unit = "section" } in
        expect_ok (S.record_ledger st row_a);
        check_int "two locations" 2 (List.length (expect_ok (S.lookup_ledger st ~address:row.address)));
        ignore (expect_ok (S.create_generation st (sample_generation ~status:Active ~base_id:b.id 1)));
        expect_ok (S.upsert_page st ~base_id:b.id ~generation:1 (sample_page "a.md"));
        expect_ok (S.delete_generation st ~base_id:b.id 1);
        check_int "ledger survives" 2 (List.length (expect_ok (S.lookup_ledger st ~address:row.address)));
        check_int "unknown address" 0 (List.length (expect_ok (S.lookup_ledger st ~address:"sha256:none"))))

  let search_base st =
    let b = sample_base ~id:(uuid 30) "search" in
    ignore (expect_ok (S.ensure_base st b));
    ignore (expect_ok (S.create_generation st (sample_generation ~status:Active ~base_id:b.id 1)));
    expect_ok
      (S.upsert_page st ~base_id:b.id ~generation:1
         (sample_page ~title:"Alpha" ~content:"the alpha guide describes widgets and gadgets" "alpha.md"));
    expect_ok
      (S.upsert_page st ~base_id:b.id ~generation:1
         (sample_page ~title:"Notes" ~content:"beta mentions alpha once" "beta.md"));
    expect_ok
      (S.upsert_page st ~base_id:b.id ~generation:1 (sample_page ~title:"Gamma" ~content:"nothing relevant here" "gamma.md"));
    expect_ok
      (S.upsert_turn st ~base_id:b.id ~generation:1
         { path = "threads/t/turn-1"; title = "Turn"; content = "alpha turn"; content_hash = "sha256:t"; metadata = `Assoc [] });
    b

  let t_search_lexical () =
    with_store (fun st ->
        let b = search_base st in
        let hits = expect_ok (S.search_lexical st ~base_id:b.id ~generation:1 ~query:"ALPHA" ~area:"pages" ~limit:10) in
        check_str_list "hits" [ "alpha.md"; "beta.md" ] (List.map (fun (h : hit) -> h.doc.path) hits);
        let alpha = List.hd hits in
        check_float "exact title 0" 0. alpha.score;
        let beta = List.nth hits 1 in
        check_float "body 100" 100. beta.score;
        let phits = expect_ok (S.search_lexical st ~base_id:b.id ~generation:1 ~query:"alp" ~area:"pages" ~limit:10) in
        check_float "prefix 10" 10. (List.hd phits).score;
        let ghits = expect_ok (S.search_lexical st ~base_id:b.id ~generation:1 ~query:"mma" ~area:"pages" ~limit:10) in
        check_str_list "substring title hit" [ "gamma.md" ] (List.map (fun (h : hit) -> h.doc.path) ghits);
        check_float "title substring 100" 100. (List.hd ghits).score;
        check_int "limit 1" 1
          (List.length (expect_ok (S.search_lexical st ~base_id:b.id ~generation:1 ~query:"alpha" ~area:"pages" ~limit:1)));
        let turns = expect_ok (S.search_lexical st ~base_id:b.id ~generation:1 ~query:"alpha" ~area:"turns" ~limit:10) in
        check_str_list "turn hits" [ "threads/t/turn-1" ] (List.map (fun (h : hit) -> h.doc.path) turns);
        check_int "no hits" 0
          (List.length (expect_ok (S.search_lexical st ~base_id:b.id ~generation:1 ~query:"zzzz" ~area:"pages" ~limit:10)));
        check_int "literal %" 0
          (List.length (expect_ok (S.search_lexical st ~base_id:b.id ~generation:1 ~query:"%" ~area:"pages" ~limit:10)));
        check_int "non-contiguous" 0
          (List.length (expect_ok (S.search_lexical st ~base_id:b.id ~generation:1 ~query:"alpha beta" ~area:"pages" ~limit:10)));
        check_string "content" "the alpha guide describes widgets and gadgets" alpha.doc.content;
        check_string "hash" "sha256:" (String.sub alpha.doc.content_hash 0 7))

  let t_search_bm25 () =
    with_store (fun st ->
        let b = search_base st in
        let index = "ix_kn_bm25t_" ^ String.concat "" (String.split_on_char '-' b.id) ^ "_g1" in
        check_bool "not ready before ensure" false
          (expect_ok (S.bm25_index_ready st ~base_id:b.id ~generation:1 ~index_name:index));
        expect_ok (S.ensure_bm25_index st ~base_id:b.id ~generation:1 ~index_name:index);
        check_bool "ready after ensure" true
          (expect_ok (S.bm25_index_ready st ~base_id:b.id ~generation:1 ~index_name:index));
        let hits = expect_ok (S.search_bm25 st ~base_id:b.id ~generation:1 ~index_name:index ~query:"widgets gadgets" ~area:"pages" ~limit:10) in
        check_bool "has hit" true (hits <> []);
        check_string "best hit" "alpha.md" (List.hd hits).doc.path;
        let hits2 = expect_ok (S.search_bm25 st ~base_id:b.id ~generation:1 ~index_name:index ~query:"beta" ~area:"pages" ~limit:10) in
        check_string "beta" "beta.md" (List.hd hits2).doc.path;
        expect_err_code Err.Bm25_not_created
          (S.search_bm25 st ~base_id:b.id ~generation:1 ~index_name:"ix_kn_bm25t_missing_g1" ~query:"alpha" ~area:"pages" ~limit:10);
        let b2 = sample_base ~id:(uuid 31) "empty" in
        ignore (expect_ok (S.ensure_base st b2));
        let index2 = "ix_kn_bm25t_" ^ String.concat "" (String.split_on_char '-' b2.id) ^ "_g1" in
        expect_ok (S.ensure_bm25_index st ~base_id:b2.id ~generation:1 ~index_name:index2);
        check_bool "empty index not created" false
          (expect_ok (S.bm25_index_ready st ~base_id:b2.id ~generation:1 ~index_name:index2));
        (* Regression: a failed CREATE INDEX inside an open transaction must
           not poison the transaction (the sync/rebuild path calls ensure
           inside one). An invalid index name makes the CREATE fail; the
           error is named and the transaction is still usable. *)
        (match S.with_tx st (fun st' ->
             match S.ensure_bm25_index st' ~base_id:b.id ~generation:1 ~index_name:index with
             | Error e -> Error e
             | Ok () -> Ok ())
         with
        | Error e -> fail ("ensure inside a transaction failed: " ^ Err.code_name e.Err.code)
        | Ok () -> ());
        check_bool "transaction still usable after ensure in tx" true
          (expect_ok (S.bm25_index_ready st ~base_id:b.id ~generation:1 ~index_name:index)))

  let t_jobs () =
    with_store (fun st ->
        let b = sample_base ~id:(uuid 32) "alpha" in
        ignore (expect_ok (S.ensure_base st b));
        let base_id = b.id in
        let j1 = expect_ok (S.enqueue_job st ~kind:Rebuild ~base_id ~dedupe_key:"rebuild:alpha" ~payload:(`Assoc [ ("reason", `String "first") ]) ~priority:5 ~max_attempts:2) in
        check_bool "queued" true (j1.status = Queued);
        check_int "attempts 0" 0 j1.attempts;
        check_int "max_attempts" 2 j1.max_attempts;
        check_int "priority" 5 j1.priority;
        let j1' = expect_ok (S.enqueue_job st ~kind:Rebuild ~base_id ~dedupe_key:"rebuild:alpha" ~payload:`Null ~priority:9 ~max_attempts:2) in
        check_bool "same open job" true (j1'.id = j1.id);
        let j2 = expect_ok (S.enqueue_job st ~kind:Sync ~base_id ~dedupe_key:"sync:alpha" ~payload:`Null ~priority:1 ~max_attempts:3) in
        check_bool "second job" true (j2.id <> j1.id);
        let c1 = Option.get (expect_ok (S.claim_job st ~owner:"w1" ~lease_seconds:60)) in
        check_bool "highest priority" true (c1.id = j1.id);
        check_bool "running" true (c1.status = Running);
        check_int "attempts 1" 1 c1.attempts;
        check_bool "lease owner" true (c1.lease_owner = Some "w1");
        expect_ok (S.heartbeat_job st ~id:c1.id ~owner:"w1" ~lease_seconds:60 ~progress:(Some (`Assoc [ ("done", `Int 3) ])));
        expect_err_code Err.Lease_lost (S.heartbeat_job st ~id:c1.id ~owner:"w2" ~lease_seconds:60 ~progress:None);
        expect_err_code Err.Lease_lost (S.complete_job st ~id:c1.id ~owner:"w2" ~result:`Null);
        expect_ok (S.complete_job st ~id:c1.id ~owner:"w1" ~result:(`Assoc [ ("ok", `Bool true) ]));
        expect_err_code Err.Lease_lost (S.complete_job st ~id:c1.id ~owner:"w1" ~result:`Null);
        let c2 = Option.get (expect_ok (S.claim_job st ~owner:"w1" ~lease_seconds:60)) in
        check_bool "j2 claimed" true (c2.id = j2.id);
        expect_ok (S.fail_job st ~id:c2.id ~owner:"w1" ~error:"boom" ~backoff_seconds:0);
        let c2b = Option.get (expect_ok (S.claim_job st ~owner:"w1" ~lease_seconds:60)) in
        check_int "attempts 2" 2 c2b.attempts;
        expect_ok (S.refund_job st ~id:c2b.id ~owner:"w1" ~available_at:0.);
        let c2c = Option.get (expect_ok (S.claim_job st ~owner:"w1" ~lease_seconds:60)) in
        check_int "refunded attempt" 2 c2c.attempts;
        expect_ok (S.fail_job st ~id:c2c.id ~owner:"w1" ~error:"boom" ~backoff_seconds:0);
        let c2d = Option.get (expect_ok (S.claim_job st ~owner:"w1" ~lease_seconds:60)) in
        check_int "attempts 3" 3 c2d.attempts;
        expect_ok (S.fail_job st ~id:c2d.id ~owner:"w1" ~error:"final" ~backoff_seconds:0);
        check_bool "nothing claimable" true (expect_ok (S.claim_job st ~owner:"w1" ~lease_seconds:60) = None);
        let j3 = expect_ok (S.enqueue_job st ~kind:Sync ~base_id ~dedupe_key:"sync:alpha" ~payload:`Null ~priority:1 ~max_attempts:1) in
        check_bool "new job after failure" true (j3.id <> j2.id);
        let c3 = Option.get (expect_ok (S.claim_job st ~owner:"w1" ~lease_seconds:1)) in
        check_bool "j3 claimed" true (c3.id = j3.id);
        expect_ok (S.complete_job st ~id:c3.id ~owner:"w1" ~result:`Null);
        let j4 = expect_ok (S.enqueue_job st ~kind:Memory_sync ~base_id ~dedupe_key:"mem:alpha" ~payload:`Null ~priority:0 ~max_attempts:1) in
        let c4 = Option.get (expect_ok (S.claim_job st ~owner:"w2" ~lease_seconds:1)) in
        check_bool "j4 claimed" true (c4.id = j4.id);
        Thread.delay 1.2;
        expect_ok (S.sweep_jobs st);
        let jobs = expect_ok (S.list_jobs st ~limit:100) in
        let find id = List.find (fun (j : job) -> j.id = id) jobs in
        check_bool "j4 failed after sweep" true ((find j4.id).status = Failed);
        check_bool "j1 succeeded" true ((find j1.id).status = Succeeded);
        check_bool "j2 failed" true ((find j2.id).status = Failed);
        let counts = expect_ok (S.job_counts st) in
        let count s = Option.value ~default:0 (List.assoc_opt s counts) in
        check_int "succeeded" 2 (count "succeeded");
        check_int "failed" 2 (count "failed");
        check_int "queued" 0 (count "queued");
        List.iter
          (fun k ->
            let key = "k:" ^ match k with Rebuild -> "r" | Retire -> "t" | Memory_sync -> "m" | Sync -> "s" in
            let j = expect_ok (S.enqueue_job st ~kind:k ~base_id ~dedupe_key:key ~payload:`Null ~priority:0 ~max_attempts:1) in
            check_bool "kind" true (j.kind = k))
          all_job_kinds)

  let t_memory_files () =
    with_store (fun st ->
        check_bool "absent" true (expect_ok (S.get_memory_file st ~path:"codex:/a.jsonl") = None);
        let m : memory_file =
          {
            path = "codex:/a.jsonl";
            engine = "codex";
            format_version = "v1";
            mtime_ms = 1_700_000_000_000L;
            size_bytes = 4096L;
            thread_id = Some "t1";
            base_id = Some (uuid 40);
            turn_count = 3;
            status = "indexed";
          }
        in
        expect_ok (S.put_memory_file st m);
        let m' = Option.get (expect_ok (S.get_memory_file st ~path:m.path)) in
        check_string "engine" "codex" m'.engine;
        check_bool "mtime" true (m'.mtime_ms = m.mtime_ms);
        check_bool "size" true (m'.size_bytes = m.size_bytes);
        check_int "turns" 3 m'.turn_count;
        check_bool "thread" true (m'.thread_id = Some "t1");
        expect_ok (S.put_memory_file st { m with turn_count = 5; status = "failed"; mtime_ms = 1_700_000_001_000L });
        let m'' = Option.get (expect_ok (S.get_memory_file st ~path:m.path)) in
        check_int "updated turns" 5 m''.turn_count;
        check_string "updated status" "failed" m''.status;
        let m2 = { m with path = "dsh:/b.jsonl"; engine = "dsh"; base_id = None; thread_id = None } in
        expect_ok (S.put_memory_file st m2);
        check_str_list "codex files" [ "codex:/a.jsonl" ]
          (List.map (fun (x : memory_file) -> x.path) (expect_ok (S.list_memory_files st ~engine:"codex")));
        check_str_list "dsh files" [ "dsh:/b.jsonl" ]
          (List.map (fun (x : memory_file) -> x.path) (expect_ok (S.list_memory_files st ~engine:"dsh")));
        check_int "no omp files" 0 (List.length (expect_ok (S.list_memory_files st ~engine:"omp"))))

  let t_principals () =
    with_store (fun st ->
        let p : principal =
          { principal_id = "agent:a1"; kind = Agent; unix_uid = Some 1001; agentos_agent_id = Some "a1"; role = Some "worker" }
        in
        check_bool "absent" true (expect_ok (S.get_principal st p.principal_id) = None);
        expect_ok (S.upsert_principal st p);
        let p' = Option.get (expect_ok (S.get_principal st p.principal_id)) in
        check_bool "kind" true (p'.kind = Agent);
        check_bool "uid" true (p'.unix_uid = Some 1001);
        check_bool "agent id" true (p'.agentos_agent_id = Some "a1");
        check_bool "role" true (p'.role = Some "worker");
        expect_ok (S.upsert_principal st { p with role = Some "lead"; unix_uid = None });
        let p'' = Option.get (expect_ok (S.get_principal st p.principal_id)) in
        check_bool "updated role" true (p''.role = Some "lead");
        check_bool "updated uid" true (p''.unix_uid = None);
        List.iter
          (fun (k, id) -> expect_ok (S.upsert_principal st { p with principal_id = id; kind = k; unix_uid = None; agentos_agent_id = None }))
          [ (Human, "human:x"); (Service, "service:agentkb"); (Cell, "cell:c1") ];
        check_bool "human" true ((Option.get (expect_ok (S.get_principal st "human:x"))).kind = Human);
        check_bool "service" true ((Option.get (expect_ok (S.get_principal st "service:agentkb"))).kind = Service);
        check_bool "cell" true ((Option.get (expect_ok (S.get_principal st "cell:c1"))).kind = Cell);
        let tk : token =
          {
            token_id = uuid 50;
            token_hash = String.make 64 'f';
            principal_id = "agent:a1";
            capabilities = [ Read; Memory; Admin_register; Admin_tokens; Admin_memory; Admin ];
            project_scope = Some [ "alpha"; "beta" ];
            memory_owner = Some "human:x";
            expires_at = Some 2_000_000_000.;
            revoked_at = None;
          }
        in
        expect_ok (S.insert_token st tk);
        expect_err_code Err.Conflict (S.insert_token st { tk with token_id = uuid 51 });
        let tk' = Option.get (expect_ok (S.find_token st ~token_hash:tk.token_hash)) in
        check_bool "token id" true (tk'.token_id = tk.token_id);
        check_bool "principal" true (tk'.principal_id = "agent:a1");
        check_bool "caps" true (tk'.capabilities = tk.capabilities);
        check_bool "scope" true (tk'.project_scope = Some [ "alpha"; "beta" ]);
        check_bool "memory owner" true (tk'.memory_owner = Some "human:x");
        check_bool "expires" true (match tk'.expires_at with Some x -> abs_float (x -. 2_000_000_000.) < 1. | None -> false);
        check_bool "not revoked" true (tk'.revoked_at = None);
        expect_ok
          (S.insert_token st
             { tk with token_id = uuid 52; token_hash = String.make 64 'e'; capabilities = [ Read ]; project_scope = None; memory_owner = None; expires_at = None });
        let tk2 = Option.get (expect_ok (S.find_token st ~token_hash:(String.make 64 'e'))) in
        check_bool "no scope" true (tk2.project_scope = None);
        check_bool "no owner" true (tk2.memory_owner = None);
        check_bool "no expiry" true (tk2.expires_at = None);
        check_bool "unknown hash" true (expect_ok (S.find_token st ~token_hash:"nope") = None);
        expect_ok (S.touch_token st ~token_id:tk.token_id);
        expect_ok (S.revoke_token st ~token_id:tk.token_id);
        let tk3 = Option.get (expect_ok (S.find_token st ~token_hash:tk.token_hash)) in
        check_bool "revoked" true (tk3.revoked_at <> None);
        expect_ok (S.revoke_token st ~token_id:tk.token_id);
        expect_err_code Err.Unknown_key (S.revoke_token st ~token_id:(uuid 999));
        expect_err_code Err.Unknown_key (S.touch_token st ~token_id:(uuid 999));
        let pid = uuid 60 in
        check_bool "no grant" false (expect_ok (S.has_memory_grant st ~principal_id:"agent:a1" ~project_id:pid));
        expect_ok (S.grant_memory st ~principal_id:"agent:a1" ~project_id:pid ~granted_by:"human:x");
        check_bool "granted" true (expect_ok (S.has_memory_grant st ~principal_id:"agent:a1" ~project_id:pid));
        check_bool "other principal" false (expect_ok (S.has_memory_grant st ~principal_id:"agent:a2" ~project_id:pid));
        expect_ok (S.revoke_memory_grant st ~principal_id:"agent:a1" ~project_id:pid);
        check_bool "revoked" false (expect_ok (S.has_memory_grant st ~principal_id:"agent:a1" ~project_id:pid)))

  let t_transactions () =
    with_store (fun st ->
        let b = sample_base ~id:(uuid 26) "alpha" in
        ignore (expect_ok (S.ensure_base st b));
        (match S.with_tx st (fun _tx -> Error (Err.make Err.Conflict "nope")) with
        | Ok () -> fail "expected error"
        | Error e -> check_bool "propagated" true (e.Err.code = Err.Conflict));
        expect_ok (S.with_tx st (fun tx -> S.upsert_page tx ~base_id:b.id ~generation:1 (sample_page "tx.md")));
        ignore (expect_ok (S.get_doc st ~base_id:b.id ~generation:1 ~area:"pages" ~path:"tx.md"));
        (match
           S.with_tx st (fun tx ->
               expect_ok (S.upsert_page tx ~base_id:b.id ~generation:1 (sample_page "tx2.md"));
               Error (Err.make Err.Conflict "fail"))
         with
        | Ok () -> fail "expected error"
        | Error _ -> ());
        expect_err_code Err.Not_found (S.get_doc st ~base_id:b.id ~generation:1 ~area:"pages" ~path:"tx2.md");
        expect_ok
          (S.with_tx st (fun tx ->
               expect_ok (S.upsert_page tx ~base_id:b.id ~generation:1 (sample_page "tx3.md"));
               (match
                  S.with_tx tx (fun tx2 ->
                      expect_ok (S.upsert_page tx2 ~base_id:b.id ~generation:1 (sample_page "tx4.md"));
                      Error (Err.make Err.Conflict "inner"))
                with
               | Error _ -> ()
               | Ok () -> fail "inner should fail");
               Ok ()));
        ignore (expect_ok (S.get_doc st ~base_id:b.id ~generation:1 ~area:"pages" ~path:"tx3.md"));
        expect_err_code Err.Not_found (S.get_doc st ~base_id:b.id ~generation:1 ~area:"pages" ~path:"tx4.md"))

  let tests : (string * (unit -> unit)) list =
    [
      ("migrate/stamp", t_migrate);
      ("projects", t_projects);
      ("bases", t_bases);
      ("generations", t_generations);
      ("docs", t_docs);
      ("concepts/edges", t_concepts);
      ("hypertext/links", t_hypertext);
      ("phrases/snapshot", t_phrases_snapshot);
      ("ledger", t_ledger);
      ("search lexical", t_search_lexical);
      ("search bm25", t_search_bm25);
      ("jobs", t_jobs);
      ("memory files", t_memory_files);
      ("principals/tokens/grants", t_principals);
      ("transactions", t_transactions);
    ]

  let cases = List.map (fun (n, f) -> Alcotest.test_case n `Quick f) tests
end
