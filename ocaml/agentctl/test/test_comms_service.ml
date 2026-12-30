let check b msg = if not b then failwith msg

let with_root f =
  let d = Filename.temp_file "agentctl-comms-service-" "" in
  Sys.remove d;
  Unix.mkdir d 0o700;
  let cleanup () = ignore (Sys.command (Printf.sprintf "rm -rf %s" (Filename.quote d))) in
  try let x = f d in cleanup (); x with e -> cleanup (); raise e

let write_exec dir name body =
  let p = Filename.concat dir name in
  let oc = open_out p in output_string oc body; close_out oc; Unix.chmod p 0o755

let () =
  with_root (fun root ->
      let bin = Filename.concat root "bin" in
      Unix.mkdir bin 0o755;
      write_exec bin "prosody" "#!/bin/sh\nexec python3 -m http.server 19360\n";
      write_exec bin "prosodyctl" "#!/bin/sh\nexit 0\n";
      let old_path = Sys.getenv_opt "PATH" in
      let old_iso = Sys.getenv_opt "AGENTCTL_OCAML_ISOLATION" in
      Unix.putenv "AGENTCTL_OCAML_ISOLATION" "0";
      Unix.putenv "PATH" (bin ^ ":" ^ (match old_path with Some p -> p | None -> "/usr/bin:/bin"));
      let spec = Spec.parse Spec.default_toml in
      match Cell_create.create ~root ~euid:1000 ~egid:1000 spec with
      | Error _ -> failwith "create"
      | Ok cell ->
          let cid = Json_util.string_default "id" cell "" in
          let ports = match Json_util.member "ports" cell with Some (`Assoc f) -> f | _ -> [] in
          let ports = List.map (fun (k, v) -> if k = "xmpp_c2s" then (k, `Int 19360) else (k, v)) ports in
          let cell = match cell with
            | `Assoc f -> `Assoc (("ports", `Assoc ports) :: List.remove_assoc "ports" f)
            | _ -> cell
          in
          State_store.write_cell root cid cell;
          let r = Comms_service.start ~root ~cell_id:cid ~cell in
          check (Json_util.bool_default "ok" r false) "comms start";
          check (Sys.file_exists (Comms_service.account_path ~root cid)) "accounts file";
          let stop = Comms_service.stop ~root ~cell_id:cid ~cell in
          check (Json_util.bool_default "ok" stop false) "comms stop";
          (match old_path with Some p -> Unix.putenv "PATH" p | None -> ());
          (match old_iso with Some v -> Unix.putenv "AGENTCTL_OCAML_ISOLATION" v | None -> Unix.putenv "AGENTCTL_OCAML_ISOLATION" "");
          print_endline "ok - comms service")
