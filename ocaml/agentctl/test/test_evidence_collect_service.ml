let check b msg = if not b then failwith msg

let with_root f =
  let d = Filename.temp_file "agentctl-evidence-service-" "" in
  Sys.remove d;
  Unix.mkdir d 0o700;
  let cleanup () = ignore (Sys.command (Printf.sprintf "rm -rf %s" (Filename.quote d))) in
  try let x = f d in cleanup (); x with e -> cleanup (); raise e

let () =
  with_root (fun root ->
      let spec = Spec.parse Spec.default_toml in
      match Cell_create.create ~root ~euid:1000 ~egid:1000 spec with
      | Error _ -> failwith "create"
      | Ok cell ->
          let cid = Json_util.string_default "id" cell "" in
          let cdir = State_store.cell_dir root cid in
          let oc = open_out (Filename.concat cdir "cell.json") in output_string oc (Yojson.Safe.to_string cell); close_out oc;
          let r = Evidence_collect_service.run ~root ~cell_id:cid in
          check (Json_util.bool_default "ok" r false) "ok";
          check (Json_util.int_default "artifacts" r 0 >= 1) "artifacts";
          check (Sys.file_exists (Json_util.string_default "report" r "")) "report";
          print_endline "ok - evidence collect service")
