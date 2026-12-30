(* Indexer loop tests against Store_fake with an injected clock. *)

open Agentkb

let cfg = Config.default ()

let ok = function Ok x -> x | Error e -> failwith (Printf.sprintf "%s: %s" (Err.code_name e.Err.code) e.Err.message)

let now = ref 1000.
let clock () = !now

let setup () =
  let store = Store_fake.create () in
  let svc = Service.Fake.make ~store ~config:cfg ~now:clock () in
  (store, svc)

let () =
  let open Alcotest in
  run "indexer"
    [
      ( "headroom",
        [
          (
            "require_headroom needs 2x base + 5 GiB", `Quick, fun () ->
              let base = Int64.mul 1024L (Int64.mul 1024L 1024L) in
              let need = Int64.add (Int64.mul 2L base) (Int64.mul 5L (Int64.mul 1024L (Int64.mul 1024L 1024L))) in
              check (result unit string) "enough" (Ok ()) (Result.map_error (fun e -> e.Err.message) (Indexer.require_headroom ~free_bytes:(fun () -> need) ~what:"memory" ~base_bytes:base ()));
              match Indexer.require_headroom ~free_bytes:(fun () -> Int64.sub need 1L) ~what:"memory" ~base_bytes:base () with
              | Error { Err.code = Err.Disk_headroom w; message } ->
                  check string "what" "memory" w;
                  check bool "message mentions headroom" true (String.length message > 10)
              | _ -> failwith "expected Disk_headroom" );
        ] );
      ( "loop",
        [
          (
            "run_until processes queued jobs then sleeps", `Quick, fun () ->
              let store, svc = setup () in
              let root = Filename.concat (Filename.get_temp_dir_name ()) (Printf.sprintf "agentkb-idx-%s" (Ids.random_hex 5)) in
              Unix.mkdir root 0o755;
              ignore (Sys.command (Printf.sprintf "git -C %s init -q && git -C %s config user.email t@e && git -C %s config user.name T" root root root));
              Unix.mkdir (Filename.concat root "docs") 0o755;
              let oc = open_out (Filename.concat root "docs/a.md") in
              output_string oc "# Alpha\n\nAlpha body.\n"; close_out oc;
              ignore (Sys.command (Printf.sprintf "git -C %s add -A && git -C %s commit -qm init" root root));
              let tok : Store_sig.token = { token_id = "a"; token_hash = ""; principal_id = "human:a"; capabilities = [ Store_sig.Admin ]; project_scope = None; memory_owner = Some "human:a"; expires_at = None; revoked_at = None } in
              ignore (ok (Service.Fake.register_project svc ~token:tok ~root ~name:(Some "demo") ~ref_:(Some "HEAD") ~path:(Some "docs") ~description:None));
              ignore (ok (Service.Fake.sync_library svc ~token:tok ~kb:"demo" ~force:true));
              ignore (ok (Service.Fake.enqueue_rebuild svc ~token:tok ~kb:"demo" ~extractor_version:None ~reason:None));
              let calls = ref 0 in
              let st = Indexer.run_until (module Store_fake) store ~owner:"idx" ~clock ~sleep:(fun _ -> incr calls; now := !now +. 1.) ~execute:(fun j -> Service.Fake.run_job svc j ()) ~stop:(fun () -> !calls >= 2) () in
              check bool "processed one" true (st.processed >= 1);
              check int "slept twice" 2 !calls;
              check bool "not running" false st.running;
              let counts = ok (Store_fake.job_counts store) in
              check int "succeeded" 1 (Option.value (List.assoc_opt "succeeded" counts) ~default:0) );
          (
            "a failing handler consumes an attempt and fails at max_attempts", `Quick, fun () ->
              let store, svc = setup () in
              ignore svc;
              ignore (ok (Store_fake.enqueue_job store ~kind:Store_sig.Memory_sync ~base_id:"" ~dedupe_key:"k" ~payload:(`Assoc []) ~priority:0 ~max_attempts:1));
              let fail () = Error (Err.make Err.Internal "boom") in
              let r = ok (Indexer.run_once (module Store_fake) store ~owner:"idx" ~clock ~sleep:(fun _ -> ()) ~execute:(fun _ -> fail ()) ()) in
              check bool "ran" true (r <> None);
              let jobs = ok (Store_fake.list_jobs store ~limit:10) in
              let j = List.hd jobs in
              check int "attempts 1" 1 j.attempts;
              check bool "failed after max" true (j.status = Store_sig.Failed);
              let r2 = ok (Indexer.run_once (module Store_fake) store ~owner:"idx" ~clock ~sleep:(fun _ -> ()) ~execute:(fun _ -> fail ()) ()) in
              check bool "no runnable job left" true (r2 = None) );
          (
            "a Disk_headroom error defers without consuming an attempt", `Quick, fun () ->
              let store, svc = setup () in
              ignore svc;
              ignore (ok (Store_fake.enqueue_job store ~kind:Store_sig.Memory_sync ~base_id:"" ~dedupe_key:"k" ~payload:(`Assoc []) ~priority:0 ~max_attempts:3));
              let r = Indexer.run_once (module Store_fake) store ~owner:"idx" ~clock ~sleep:(fun _ -> ()) ~execute:(fun _ -> Error (Err.make (Err.Disk_headroom "memory") "disk-headroom: full")) () in
              (match r with Error { Err.code = Err.Disk_headroom _; _ } -> () | _ -> failwith "expected Disk_headroom");
              let jobs = ok (Store_fake.list_jobs store ~limit:10) in
              let j = List.hd jobs in
              check int "attempts refunded" 0 j.attempts;
              check bool "queued" true (j.status = Store_sig.Queued);
              check bool "deferred in status" true (j.available_at > 1000.) );
        ] );
    ]
