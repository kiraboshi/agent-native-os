let check b msg = if not b then failwith msg

let with_root f =
  let d = Filename.temp_file "agentctl-exec-service-" "" in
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
          let r = Cell_exec_service.run ~root ~cell_id:cid ~cmd:[ "/bin/sh"; "-c"; "echo hi; echo err >&2" ] in
          check (Json_util.bool_default "ok" r false) "ok";
          check (Json_util.string_default "stdout" r "" = "hi\n") "stdout";
          check (Json_util.string_default "stderr" r "" = "err\n") "stderr";
          print_endline "ok - cell exec service")
