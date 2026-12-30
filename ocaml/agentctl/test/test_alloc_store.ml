let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg
let with_root f = let d = Filename.temp_file "agentctl-alloc-" "" in Sys.remove d; Unix.mkdir d 0o700; let cleanup () = ignore (Sys.command (Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x = f d in cleanup (); x with e -> cleanup (); raise e

let test_registry () =
  with_root (fun root ->
      let path = Filename.concat (Filename.concat root "runtime") "controller/alloc.json" in
      let plan = Alloc_store.with_locked_registry path (fun r ->
          let idx = Alloc_store.allocate_index r in
          let p = Alloc.plan_for_index idx in
          (p, Alloc_store.record_cell r ~cell_id:"c-1" ~index:idx ~created_at:"now")) in
      check (plan.index = 0) "index";
      let r2 = Alloc_store.read_registry path in
      check (List.mem_assoc "c-1" r2.cells) "persisted";
      let r3 = Alloc_store.remove_cell r2 ~cell_id:"c-1" in
      check (r3.cells = []) "removed";
      check (Json_util.int_default "index" (List.assoc "c-1" r2.cells) 1 = 0) "row")

let test_status () =
  with_root (fun root ->
      let cid = "c-1" in
      let cell = `Assoc [ ("id", `String cid); ("status", `String "created"); ("tier", `String "same-uid"); ("ports", `Assoc []); ("xmpp", `Assoc [ ("domain", `String "c-1.cells.local") ]); ("mirror", `Assoc [ ("integrity", `String "best-effort") ]) ] in
      State_store.write_cell root cid cell;
      check (match Cell_status.status_view ~root ~cell_id:cid () with Ok j -> Json_util.string_default "state" j "" = "created" | _ -> false) "status";
      let gc = Cell_status.gc_candidates ~root ~now:"2000-01-01" in
      check (match Json_util.member "reap" gc with Some (`List []) -> true | _ -> false) "gc empty")

let () = List.iter (fun (name, f) -> try f (); print_endline ("ok - " ^ name) with e -> Printf.eprintf "FAIL - %s: %s\n" name (Printexc.to_string e); exit 1) [ ("registry", test_registry); ("status", test_status) ]
