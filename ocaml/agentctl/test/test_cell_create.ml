let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg
let with_root f = let d = Filename.temp_file "agentctl-create-" "" in Sys.remove d; Unix.mkdir d 0o700; let cleanup () = ignore (Sys.command (Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x = f d in cleanup (); x with e -> cleanup (); raise e

let test_create_destroy () =
  with_root (fun root ->
      let spec = Spec.parse Spec.default_toml in
      match Cell_create.create ~root ~euid:1000 ~egid:1000 spec with
      | Error _ -> fail "create failed"
      | Ok cell ->
          let cid = Json_util.string_default "id" cell "" in
          check (cid <> "") "id";
          check (match State_store.read_cell root cid with Ok _ -> true | _ -> false) "stored";
          check (match Cell_create.destroy ~root ~cell_id:cid ~confirm:None ~yes:false with Error _ -> true | _ -> false) "confirm";
          check (match Cell_create.destroy ~root ~cell_id:cid ~confirm:(Some cid) ~yes:false with Ok j -> Json_util.bool_default "ok" j false | _ -> false) "destroy";
          check (not (Sys.file_exists (State_store.cell_dir root cid))) "removed")

let test_bad_spec () =
  let spec = Spec.parse "version = 1\n[account]\ntier = \"nope\"\n" in
  check (match Cell_create.create ~root:"/tmp/never" ~euid:1 ~egid:1 spec with Error (`Spec_invalid _) -> true | _ -> false) "invalid"

let () = List.iter (fun (name, f) -> try f (); print_endline ("ok - " ^ name) with e -> Printf.eprintf "FAIL - %s: %s\n" name (Printexc.to_string e); exit 1) [ ("create/destroy", test_create_destroy); ("bad spec", test_bad_spec) ]
