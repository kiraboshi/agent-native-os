let _check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-quota-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  let spec = Spec.parse Spec.default_toml in
  match Cell_create.create ~root ~euid:1000 ~egid:1000 spec with
  | Error _ -> failwith "create"
  | Ok cell ->
      let cid = Json_util.string_default "id" cell "" in
      let r = Cell_quota_service.show ~root ~cell_id:cid ~cell in
      ignore r;
      print_endline "ok - cell quota service")
