(* Harness adapter tests with tiny SYNTHETIC fixtures written to a temporary
   directory: dsh (zstd multi-frame), codex, pi, omp. *)

open Agentkb
module S = Harness_sig

let tmpdir () =
  let base = Filename.temp_file "agentkb-harness-" "" in
  Sys.remove base;
  Unix.mkdir base 0o755;
  base

let write path content =
  let rec mk d = if Sys.file_exists d then () else (mk (Filename.dirname d); Unix.mkdir d 0o755) in
  mk (Filename.dirname path);
  let oc = open_out_bin path in
  output_string oc content;
  close_out oc

let env_with ~dsh ~codex ~pi ~omp =
  {
    S.home = "/nonexistent-home";
    dsh_home = dsh;
    codex_home = codex;
    pi_home = pi;
    omp_home = omp;
    extra_roots = [];
  }

(* Compress each line as its own zstd frame (the DSH log layout: many small
   frames, each one JSONL row). Uses the zstd CLI. *)
let write_dsh_frames path lines =
  let frames =
    List.map
      (fun line ->
        (* CLOEXEC: the child must not inherit the other ends of its own pipes *)
        let r, w = Unix.pipe ~cloexec:true () in
        let e, e_r = Unix.pipe ~cloexec:true () in
        Unix.close e_r;
        let in_r, in_w = Unix.pipe ~cloexec:true () in
        let pid = Unix.create_process "zstd" [| "zstd"; "-q"; "-c"; "--no-check"; "-" |] in_r w e in
        Unix.close in_r; Unix.close w; Unix.close e;
        ignore (Unix.write_substring in_w (line ^ "\n") 0 (String.length line + 1));
        Unix.close in_w;
        let buf = Buffer.create 256 in
        let tmp = Bytes.create 4096 in
        let rec rd () = match Unix.read r tmp 0 4096 with 0 -> () | n -> Buffer.add_subbytes buf tmp 0 n; rd () in
        rd ();
        Unix.close r;
        ignore (Unix.waitpid [] pid);
        Buffer.contents buf)
      lines
  in
  write path (String.concat "" frames)

let json lines = String.concat "\n" lines ^ "\n"

let line j = Yojson.Safe.to_string j

(* ---------- codex ---------- *)

let codex_lines =
  [
    line (`Assoc [ ("timestamp", `String "2026-12-30T00:00:00.000Z"); ("type", `String "session_meta");
                   ("payload", `Assoc [ ("id", `String "c0de0000-0000-7000-8000-000000000001"); ("cwd", `String "/p/one"); ("timestamp", `String "2026-12-30T00:00:00.000Z"); ("model_provider", `String "openai") ]) ]);
    line (`Assoc [ ("timestamp", `String "2026-12-30T00:00:01.000Z"); ("type", `String "turn_context"); ("payload", `Assoc [ ("model", `String "gpt-x") ]) ]);
    line (`Assoc [ ("timestamp", `String "2026-12-30T00:00:01.000Z"); ("type", `String "event_msg"); ("payload", `Assoc [ ("type", `String "task_started") ]) ]);
    line (`Assoc [ ("timestamp", `String "2026-12-30T00:00:01.000Z"); ("type", `String "response_item");
                   ("payload", `Assoc [ ("type", `String "message"); ("role", `String "user");
                                        ("content", `List [ `Assoc [ ("type", `String "input_text"); ("text", `String "<environment_context>\n cwd") ] ]) ]) ]);
    line (`Assoc [ ("timestamp", `String "2026-12-30T00:00:02.000Z"); ("type", `String "response_item");
                   ("payload", `Assoc [ ("type", `String "message"); ("role", `String "user");
                                        ("content", `List [ `Assoc [ ("type", `String "input_text"); ("text", `String "codex request") ] ]) ]) ]);
    line (`Assoc [ ("timestamp", `String "2026-12-30T00:00:03.000Z"); ("type", `String "response_item");
                   ("payload", `Assoc [ ("type", `String "message"); ("role", `String "developer");
                                        ("content", `List [ `Assoc [ ("type", `String "input_text"); ("text", `String "dev noise") ] ]) ]) ]);
    line (`Assoc [ ("timestamp", `String "2026-12-30T00:00:04.000Z"); ("type", `String "response_item");
                   ("payload", `Assoc [ ("type", `String "message"); ("role", `String "assistant");
                                        ("content", `List [ `Assoc [ ("type", `String "output_text"); ("text", `String "codex commentary") ] ]) ]) ]);
    line (`Assoc [ ("timestamp", `String "2026-12-30T00:00:05.000Z"); ("type", `String "event_msg");
                   ("payload", `Assoc [ ("type", `String "task_complete"); ("last_agent_message", `String "codex final") ]) ]);
    "{not json torn tail";
  ]

let codex_header_meta =
  line (`Assoc [ ("type", `String "session_meta");
                 ("payload", `Assoc [ ("id", `String "c0de0000-0000-7000-8000-000000000002"); ("cwd", `String "/p/two"); ("thread_source", `String "guardian_review") ]) ])

let test_codex () =
  let root = tmpdir () in
  let dir = Filename.concat root "codex/sessions/2026/12/30" in
  let f1 = Filename.concat dir "rollout-2026-12-30T00-00-00-c0de0000-0000-7000-8000-000000000001.jsonl" in
  write f1 (json codex_lines);
  write (Filename.concat dir "rollout-2026-12-30T00-00-00-c0de0000-0000-7000-8000-000000000002.jsonl") (json [ codex_header_meta ]);
  let env = env_with ~dsh:(Filename.concat root "dsh") ~codex:(Filename.concat root "codex") ~pi:(Filename.concat root "pi") ~omp:(Filename.concat root "omp") in
  let sources = Harness_codex.list env ~since:0. ~max_files:100 in
  Alcotest.(check int) "two rollouts" 2 (List.length sources);
  let src = List.find (fun (s : S.source) -> Filename.basename s.path = Filename.basename f1) sources in
  Alcotest.(check bool) "key" true (S.is_source_key_for S.Codex src.key);
  (match Harness_codex.header src with
  | Ok (Some h) ->
      Alcotest.(check string) "thread id" "c0de0000-0000-7000-8000-000000000001" h.thread_id;
      Alcotest.(check (option string)) "cwd" (Some "/p/one") h.cwd;
      Alcotest.(check (option string)) "no exclusion" None h.excluded
  | _ -> Alcotest.fail "codex header");
  let guardian = List.find (fun (s : S.source) -> s.path <> f1) sources in
  (match Harness_codex.header guardian with
  | Ok (Some h) -> Alcotest.(check (option string)) "guardian excluded" (Some "guardian-review") h.excluded
  | _ -> Alcotest.fail "guardian header");
  (match Harness_codex.events src with
  | Error e -> Alcotest.fail (S.read_error_to_string e)
  | Ok events ->
      let turns = Reducer.reduce ~engine:S.Codex ~origin:S.Interactive ~transcript:src.key events in
      Alcotest.(check int) "one turn" 1 (List.length turns);
      let t = List.hd turns in
      Alcotest.(check string) "request" "codex request" t.request;
      Alcotest.(check string) "final report" "codex final" t.response;
      Alcotest.(check (option string)) "model" (Some "gpt-x") t.model);
  (* the list bound *)
  Alcotest.(check int) "max_files bound" 1 (List.length (Harness_codex.list env ~since:0. ~max_files:1))

let test_codex_child_file () =
  let root = tmpdir () in
  let dir = Filename.concat root "codex/sessions/2026/12/30" in
  let parent = "c0de0000-0000-7000-8000-00000000000a" in
  let child = "c0de0000-0000-7000-8000-00000000000b" in
  let f = Filename.concat dir ("rollout-2026-12-30T00-00-00-" ^ parent ^ "_" ^ child ^ ".jsonl") in
  write f
    (json
       [
         line (`Assoc [ ("type", `String "session_meta"); ("payload", `Assoc [ ("id", `String parent); ("cwd", `String "/p") ]) ]);
         line (`Assoc [ ("type", `String "response_item"); ("payload", `Assoc [ ("type", `String "message"); ("role", `String "user"); ("content", `List [ `Assoc [ ("type", `String "input_text"); ("text", `String "hi") ] ]) ]) ]);
         line (`Assoc [ ("type", `String "response_item"); ("payload", `Assoc [ ("type", `String "message"); ("role", `String "assistant"); ("content", `List [ `Assoc [ ("type", `String "output_text"); ("text", `String "yo") ] ]) ]) ]);
       ]);
  let src : S.source = { key = S.source_key S.Codex f; mtime_ms = 0L; size_bytes = 0L; path = f } in
  match Harness_codex.header src with
  | Ok (Some h) ->
      Alcotest.(check string) "child id from the file name" child h.thread_id;
      Alcotest.(check (option string)) "parent from session_meta" (Some parent) h.parent_thread_id
  | _ -> Alcotest.fail "child header"

(* ---------- pi ---------- *)

let pi_lines =
  let o l = `Assoc (List.map (fun (k, v) -> (k, v)) l) in
  let s t = `String t in
  [
    line (o [ ("type", s "session"); ("version", `Int 3); ("id", s "pi-s1"); ("timestamp", s "2026-12-30T01:00:00Z"); ("cwd", s "/p/pi") ]);
    line (o [ ("type", s "model_change"); ("provider", s "prov"); ("modelId", s "m-pi") ]);
    line (o [ ("type", s "message"); ("timestamp", s "t1");
              ("message", o [ ("role", s "user"); ("content", `List [ o [ ("type", s "text"); ("text", s "pi question") ] ]) ]) ]);
    line (o [ ("type", s "message"); ("timestamp", s "t2");
              ("message", o [ ("role", s "assistant"); ("model", s "m-pi"); ("provider", s "prov");
                              ("content", `List [ o [ ("type", s "thinking"); ("text", s "hmm") ]; o [ ("type", s "text"); ("text", s "pi answer") ]; o [ ("type", s "toolCall") ] ]) ]) ]);
    line (o [ ("type", s "message"); ("message", o [ ("role", s "toolResult"); ("content", `List [ o [ ("type", s "text"); ("text", s "tool output") ] ]) ]) ]);
    line (o [ ("type", s "message"); ("message", o [ ("role", s "developer"); ("content", `List [ o [ ("type", s "text"); ("text", s "dev") ] ]) ]) ]);
    "garbage line";
  ]

let test_pi () =
  let root = tmpdir () in
  let slug = Filename.concat root "pi/agent/sessions/--p-pi--" in
  let f = Filename.concat slug "2026-12-30T01-00-00Z_pi-s1.jsonl" in
  write f (json pi_lines);
  let env = env_with ~dsh:(Filename.concat root "dsh") ~codex:(Filename.concat root "codex") ~pi:(Filename.concat root "pi") ~omp:(Filename.concat root "omp") in
  let sources = Harness_pi.list env ~since:0. ~max_files:10 in
  Alcotest.(check int) "one pi session in a cwd-slug dir" 1 (List.length sources);
  let src = List.hd sources in
  (match Harness_pi.header src with
  | Ok (Some h) ->
      Alcotest.(check string) "id" "pi-s1" h.thread_id;
      Alcotest.(check (option string)) "cwd" (Some "/p/pi") h.cwd
  | _ -> Alcotest.fail "pi header");
  match Harness_pi.events src with
  | Error e -> Alcotest.fail (S.read_error_to_string e)
  | Ok events ->
      let turns = Reducer.reduce ~engine:S.Pi ~origin:S.Interactive ~transcript:src.key events in
      Alcotest.(check int) "one turn" 1 (List.length turns);
      let t = List.hd turns in
      Alcotest.(check string) "request" "pi question" t.request;
      Alcotest.(check string) "text blocks only" "pi answer" t.response;
      Alcotest.(check (option string)) "model" (Some "m-pi") t.model;
      Alcotest.(check (option string)) "provider" (Some "prov") t.provider

(* ---------- omp ---------- *)

let omp_lines =
  [
    line (`Assoc [ ("type", `String "title"); ("title", `String "Synthetic title") ]);
    line (`Assoc [ ("type", `String "session"); ("version", `Int 3); ("id", `String "omp-s1"); ("timestamp", `String "2026-12-30T02:00:00Z"); ("cwd", `String "/p/omp") ]);
    line (`Assoc [ ("type", `String "custom"); ("customType", `String "session_activation") ]);
    line (`Assoc [ ("type", `String "custom_message"); ("customType", `String "collab-prompt"); ("content", `String "not a message") ]);
    line (`Assoc [ ("type", `String "message"); ("message", `Assoc [ ("role", `String "user"); ("content", `List [ `Assoc [ ("type", `String "text"); ("text", `String "omp question") ] ]) ]) ]);
    line (`Assoc [ ("type", `String "message"); ("message", `Assoc [ ("role", `String "assistant"); ("model", `String "m-omp"); ("provider", `String "fws");
                                                                      ("content", `List [ `Assoc [ ("type", `String "text"); ("text", `String "omp answer") ] ]) ]) ]);
    line (`Assoc [ ("type", `String "model_usage"); ("model", `String "m-omp") ]);
    line (`Assoc [ ("type", `String "title_change"); ("title", `String "Renamed") ]);
  ]

let test_omp () =
  let root = tmpdir () in
  let slug = Filename.concat root "omp/agent/sessions/-p-omp" in
  let f = Filename.concat slug "2026-12-30T02-00-00Z_omp-s1.jsonl" in
  write f (json omp_lines);
  (* a sibling directory is not a session *)
  Unix.mkdir (Filename.concat slug "2026-12-30T02-00-00Z_omp-s1") 0o755;
  write (Filename.concat slug "2026-12-30T02-00-00Z_omp-s1/local/0.log") "x";
  let env = env_with ~dsh:(Filename.concat root "dsh") ~codex:(Filename.concat root "codex") ~pi:(Filename.concat root "pi") ~omp:(Filename.concat root "omp") in
  let sources = Harness_omp.list env ~since:0. ~max_files:10 in
  Alcotest.(check int) "only the jsonl" 1 (List.length sources);
  let src = List.hd sources in
  match Harness_omp.events src with
  | Error e -> Alcotest.fail (S.read_error_to_string e)
  | Ok events ->
      let turns = Reducer.reduce ~engine:S.Omp ~origin:S.Interactive ~transcript:src.key events in
      Alcotest.(check int) "one turn" 1 (List.length turns);
      let t = List.hd turns in
      Alcotest.(check string) "request" "omp question" t.request;
      Alcotest.(check string) "answer" "omp answer" t.response;
      Alcotest.(check (option string)) "per-message model" (Some "m-omp") t.model;
      Alcotest.(check (option string)) "provider" (Some "fws") t.provider;
      Alcotest.(check (option string)) "title from title_change" (Some "Renamed") t.header_title

(* ---------- dsh ---------- *)

let dsh_header =
  line (`Assoc [ ("type", `String "session"); ("version", `Int 4); ("id", `String "11111111-2222-7333-8444-555555555555");
                 ("createdAt", `Int 1798502981764); ("cwd", `String "/p/dsh"); ("isSeeded", `Bool false) ])

let dsh_events =
  let s t = `String t in
  let o l = `Assoc l in
  let msg role content source = o [ ("role", s role); ("content", `List content); ("source", o source) ] in
  let text t = o [ ("type", s "text"); ("text", s t) ] in
  let ev typ seq time data = line (o [ ("type", s typ); ("seq", `Int seq); ("time", `Int time); ("data", o data) ]) in
  [
    ev "model/selection" 1 1798502982000 [ ("provider", s "fireworks"); ("model", s "m-dsh") ];
    ev "turn/start" 2 1798502983000 [ ("turn", `Int 1) ];
    ev "user/message" 3 1798502983000 [ ("role", s "user"); ("id", s "u1"); ("source", o [ ("kind", s "user") ]); ("content", `List [ text "dsh question" ]) ];
    ev "user/message" 4 1798502983001 [ ("role", s "user"); ("source", o [ ("kind", s "runtime-context"); ("form", s "snapshot") ]); ("content", `List [ text "<system-reminder>noise</system-reminder>" ]) ];
    ev "user/message" 5 1798502983002 [ ("role", s "user"); ("source", o [ ("kind", s "skill-catalog"); ("form", s "catalog") ]); ("content", `List [ text "skills" ]) ];
    ev "assistant/message" 6 1798502984000
      [ ("turn", `Int 1); ("step", `Int 1);
        ("message", msg "assistant" [ o [ ("type", s "reasoning"); ("text", s "thinking") ]; o [ ("type", s "tool-call") ] ] [ ("kind", s "model"); ("provider", s "fireworks"); ("model", s "m-dsh") ]) ];
    ev "assistant/message" 7 1798502985000
      [ ("turn", `Int 1); ("step", `Int 2);
        ("message", msg "assistant" [ text "dsh answer" ] [ ("kind", s "model"); ("provider", s "fireworks"); ("model", s "m-dsh") ]) ];
    ev "turn/end" 8 1798502986000 [ ("turn", `Int 1); ("reason", o [ ("kind", s "completed") ]) ];
    ev "session/title" 9 1798502987000 [ ("title", s "Dsh title") ];
    "{torn tail";
  ]

let dsh_subagent_header =
  line (`Assoc [ ("type", `String "session"); ("version", `Int 4); ("id", `String "aaaaaaaa-2222-7333-8444-555555555555");
                 ("createdAt", `Int 1798502981764); ("cwd", `String "/p/dsh"); ("parentSession", `String "session-11111111-2222-7333-8444-555555555555");
                 ("origin", `String "subagent"); ("delegationDepth", `Int 1) ])

let dsh_v3_header = line (`Assoc [ ("type", `String "session"); ("version", `Int 3); ("id", `String "old"); ("cwd", `String "/p") ])

let test_dsh () =
  let root = tmpdir () in
  let sess = Filename.concat root "dsh/sessions/--p-dsh--/11111111-2222-7333-8444-555555555555" in
  let f = Filename.concat sess "session.v4.jsonl.zstd" in
  write_dsh_frames f (dsh_header :: dsh_events);
  write (Filename.concat sess "session.lock") "";
  let env = env_with ~dsh:(Filename.concat root "dsh") ~codex:(Filename.concat root "codex") ~pi:(Filename.concat root "pi") ~omp:(Filename.concat root "omp") in
  let sources = Harness_dsh.list env ~since:0. ~max_files:10 in
  Alcotest.(check int) "one session log" 1 (List.length sources);
  let src = List.hd sources in
  (match Harness_dsh.header src with
  | Ok (Some h) ->
      Alcotest.(check string) "id" "11111111-2222-7333-8444-555555555555" h.thread_id;
      Alcotest.(check (option string)) "cwd" (Some "/p/dsh") h.cwd;
      Alcotest.(check (option string)) "started (ms -> ISO 8601)" (Some "2026-12-29T00:09:41.763-00:00") h.started_at;
      Alcotest.(check (option string)) "no hint" None (Option.map S.origin_to_string h.origin_hint)
  | _ -> Alcotest.fail "dsh header");
  (match Harness_dsh.events src with
  | Error e -> Alcotest.fail (S.read_error_to_string e)
  | Ok events ->
      let turns = Reducer.reduce ~engine:S.Dsh ~origin:S.Interactive ~transcript:src.key events in
      Alcotest.(check int) "one turn" 1 (List.length turns);
      let t = List.hd turns in
      Alcotest.(check string) "human request only" "dsh question" t.request;
      Alcotest.(check string) "text blocks only" "dsh answer" t.response;
      Alcotest.(check (option string)) "model" (Some "m-dsh") t.model;
      Alcotest.(check (option string)) "provider" (Some "fireworks") t.provider;
      Alcotest.(check (option string)) "thread title" (Some "Dsh title") t.header_title);
  (* subagent header *)
  let f2 = Filename.concat root "dsh/sessions/--p-dsh--/aaaaaaaa-2222-7333-8444-555555555555/session.v4.jsonl.zstd" in
  write_dsh_frames f2 [ dsh_subagent_header ];
  let src2 : S.source = { key = S.source_key S.Dsh f2; mtime_ms = 0L; size_bytes = 0L; path = f2 } in
  (match Harness_dsh.header src2 with
  | Ok (Some h) ->
      Alcotest.(check (option string)) "origin hint subagent" (Some "subagent") (Option.map S.origin_to_string h.origin_hint);
      Alcotest.(check (option string)) "parent" (Some "session-11111111-2222-7333-8444-555555555555") h.parent_thread_id
  | _ -> Alcotest.fail "subagent header");
  (* version gate *)
  let f3 = Filename.concat root "dsh/sessions/x/old/session.v4.jsonl.zstd" in
  write_dsh_frames f3 [ dsh_v3_header ];
  let src3 : S.source = { key = S.source_key S.Dsh f3; mtime_ms = 0L; size_bytes = 0L; path = f3 } in
  match Harness_dsh.header src3 with
  | Error (S.Format_changed _) -> ()
  | _ -> Alcotest.fail "version 3 must be refused"

let test_dsh_truncated_frame () =
  let root = tmpdir () in
  let f = Filename.concat root "dsh/sessions/x/s/session.v4.jsonl.zstd" in
  write_dsh_frames f (dsh_header :: dsh_events);
  (* cut the file in the middle: the frames before the cut still decode *)
  let content = In_channel.with_open_bin f In_channel.input_all in
  let half = String.length content * 2 / 3 in
  write f (String.sub content 0 half);
  let src : S.source = { key = S.source_key S.Dsh f; mtime_ms = 0L; size_bytes = 0L; path = f } in
  match Harness_dsh.header src with
  | Ok (Some h) -> Alcotest.(check string) "header survives a torn tail" "11111111-2222-7333-8444-555555555555" h.thread_id
  | Ok None -> Alcotest.fail "header missing"
  | Error e -> Alcotest.fail (S.read_error_to_string e)

(* ---------- env and keys ---------- *)

let test_env () =
  let env = S.env_of_lookup ~lookup:(function "HOME" -> Some "/h" | "DSH_HOME" -> Some "/d" | _ -> None) in
  Alcotest.(check string) "DSH_HOME" "/d" env.dsh_home;
  Alcotest.(check string) "CODEX_HOME default" "/h/.codex" env.codex_home;
  Alcotest.(check string) "PI_HOME default" "/h/.pi" env.pi_home;
  Alcotest.(check string) "OMP_HOME default" "/h/.omp" env.omp_home;
  Alcotest.(check (option string)) "key engine" (Some "dsh") (Option.map S.engine_to_string (S.engine_of_key "dsh:/a/b"));
  Alcotest.(check (option string)) "unknown engine" None (Option.map S.engine_to_string (S.engine_of_key "claude:/a"))

(* ---------- memory source helpers ---------- *)

let project ?(removed = false) id slug root : Store_sig.project =
  {
    Store_sig.id;
    slug;
    root_path = root;
    git_common_dir = None;
    default_branch = None;
    docs_path = None;
    whole_repo = false;
    owner_principal = "local:owner";
    removed_at = (if removed then Some 1.0 else None);
  }

let test_project_mapping () =
  let p1 = project "p1" "one" "/work/one" in
  let p2 = project "p2" "two" "/work/one/sub" in
  let p3 = project ~removed:true "p3" "three" "/work/one/sub/deep" in
  let projects = [ p1; p2; p3 ] in
  (match Memory_source.project_for_cwd projects "/work/one/sub/x" with
  | Some p -> Alcotest.(check string) "longest registered root wins" "p2" p.Store_sig.id
  | None -> Alcotest.fail "expected a project");
  (match Memory_source.project_for_cwd projects "/work/one" with
  | Some p -> Alcotest.(check string) "exact root" "p1" p.Store_sig.id
  | None -> Alcotest.fail "expected p1");
  (match Memory_source.project_for_cwd projects "/work/one/sub/deep/x" with
  | Some p -> Alcotest.(check string) "removed projects are ignored" "p2" p.Store_sig.id
  | None -> Alcotest.fail "expected p2");
  Alcotest.(check (option string)) "outside every root" None
    (Option.map (fun (p : Store_sig.project) -> p.id) (Memory_source.project_for_cwd projects "/elsewhere"));
  Alcotest.(check (option string)) "prefix must end at a path boundary" None
    (Option.map (fun (p : Store_sig.project) -> p.id) (Memory_source.project_for_cwd projects "/work/onex"))

let test_origin () =
  let h ?cwd ?hint () = { S.thread_id = "t"; parent_thread_id = None; cwd; started_at = None; origin_hint = hint; title = None; excluded = None } in
  let automated_roots = [ "/work/bots" ] in
  Alcotest.(check string) "interactive default" "interactive"
    (S.origin_to_string (Memory_source.origin_of ~automated_roots (h ~cwd:"/work/app" ())));
  Alcotest.(check string) "cwd under an automated root" "automated"
    (S.origin_to_string (Memory_source.origin_of ~automated_roots (h ~cwd:"/work/bots/run1" ())));
  Alcotest.(check string) "header hint wins" "subagent"
    (S.origin_to_string (Memory_source.origin_of ~automated_roots (h ~cwd:"/work/bots/run1" ~hint:S.Subagent ())));
  Alcotest.(check string) "board hint" "board"
    (S.origin_to_string (Memory_source.origin_of ~automated_roots (h ~hint:S.Board ())));
  Alcotest.(check string) "fleet hint" "fleet"
    (S.origin_to_string (Memory_source.origin_of ~automated_roots (h ~hint:S.Fleet ())));
  Alcotest.(check bool) "automated cwd" true (Memory_source.is_automated_cwd automated_roots "/work/bots/x");
  Alcotest.(check bool) "not automated" false (Memory_source.is_automated_cwd automated_roots "/work/botsx")

let test_git_common_dir () =
  let root = tmpdir () in
  let repo = Filename.concat root "repo" in
  let wt = Filename.concat root "wt" in
  write (Filename.concat repo ".git/HEAD") "ref: refs/heads/main\n";
  write (Filename.concat wt ".git") ("gitdir: " ^ repo ^ "/.git/worktrees/wt\n");
  write (Filename.concat wt "src/a.ml") "";
  Alcotest.(check (option string)) "worktree maps to the common git dir" (Some (repo ^ "/.git"))
    (Memory_source.git_common_dir_of_cwd wt);
  Alcotest.(check (option string)) "plain repo" (Some (repo ^ "/.git")) (Memory_source.git_common_dir_of_cwd (Filename.concat repo "src"));
  Alcotest.(check (option string)) "no repo" None (Memory_source.git_common_dir_of_cwd root)

let () =
  Alcotest.run "ingest_harness"
    [
      ( "harness",
        [
          Alcotest.test_case "codex rollout" `Quick test_codex;
          Alcotest.test_case "codex child file" `Quick test_codex_child_file;
          Alcotest.test_case "pi session" `Quick test_pi;
          Alcotest.test_case "omp session" `Quick test_omp;
          Alcotest.test_case "dsh native log (zstd frames)" `Quick test_dsh;
          Alcotest.test_case "dsh torn tail" `Quick test_dsh_truncated_frame;
          Alcotest.test_case "env and keys" `Quick test_env;
          Alcotest.test_case "project mapping" `Quick test_project_mapping;
          Alcotest.test_case "origin resolution" `Quick test_origin;
          Alcotest.test_case "git common dir (worktree)" `Quick test_git_common_dir;
        ] );
    ]
