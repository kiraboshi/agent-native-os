let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-msgboard-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e

let () =
  with_root (fun root ->
      let spec = Spec.parse Spec.default_toml in
      match Cell_create.create ~root ~euid:1000 ~egid:1000 spec with
      | Error _ -> failwith "create"
      | Ok cell ->
          let cid = Json_util.string_default "id" cell "" in
          let cdir = State_store.cell_dir root cid in
          let data = Filename.concat (Filename.concat (Filename.concat cdir "comms") "msgboard") "board-data" in
          State_store.rec_mkdir data;
          let oc = open_out (Filename.concat data "operator.token") in output_string oc "op"; close_out oc;
          let r = Msgboard_service.operator_token ~root ~cell_id:cid in
          check (r = Some "op") "operator token";
          print_endline "ok - msgboard service")
