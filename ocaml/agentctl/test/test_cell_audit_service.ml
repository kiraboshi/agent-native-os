let _check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-audit-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  match Cell_create.create ~root ~euid:1000 ~egid:1000 (Spec.parse Spec.default_toml) with
  | Error _ -> failwith "create"
  | Ok cell -> let cid=Json_util.string_default "id" cell "" in (match Cell_audit_service.verify ~root ~cell_id:cid with Ok _ -> () | Error _ -> failwith "verify"); print_endline "ok - cell audit service")
