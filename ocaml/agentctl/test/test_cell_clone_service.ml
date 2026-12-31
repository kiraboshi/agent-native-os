let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-clone-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  let spec = Spec.parse Spec.default_toml in
  match Cell_create.create ~root ~euid:1000 ~egid:1000 spec with
  | Error _ -> failwith "create"
  | Ok cell ->
      let cid = Json_util.string_default "id" cell "" in
      let cell = match cell with `Assoc f -> `Assoc (("status", `String "stopped") :: List.remove_assoc "status" f) | _ -> cell in
      State_store.write_cell root cid cell;
      let r = Cell_clone_service.clone ~root ~source_id:cid ~target_spec:None ~_force:false in
      check (match r with Ok j -> Json_util.bool_default "ok" j false | Error _ -> false) "clone";
      print_endline "ok - cell clone service")
