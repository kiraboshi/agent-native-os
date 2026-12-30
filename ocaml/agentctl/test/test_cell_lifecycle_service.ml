let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let with_root f =
  let d = Filename.temp_file "agentctl-lifecycle-" "" in
  Sys.remove d;
  Unix.mkdir d 0o700;
  let cleanup () = ignore (Sys.command (Printf.sprintf "rm -rf %s" (Filename.quote d))) in
  try let x = f d in cleanup (); x with e -> cleanup (); raise e

let write_fake_tool dir name script =
  let p = Filename.concat dir name in
  let oc = open_out p in
  output_string oc "#!/bin/sh\n";
  output_string oc script;
  close_out oc;
  Unix.chmod p 0o755;
  p

let test_start_stop () =
  with_root (fun root ->
      let bindir = Filename.concat root "bin" in
      Unix.mkdir bindir 0o700;
      ignore (write_fake_tool bindir "prosody" "exec python3 -m http.server 19300\n");
      ignore (write_fake_tool bindir "dsh" "exec python3 -m http.server 19301\n");
      let old_path = Sys.getenv_opt "PATH" in
      Unix.putenv "PATH" (bindir ^ ":" ^ (match old_path with Some p -> p | None -> "/usr/bin:/bin"));
      let spec = Spec.parse Spec.default_toml in
      match Cell_create.create ~root ~euid:1000 ~egid:1000 spec with
      | Error _ -> fail "create failed"
      | Ok cell ->
          let cid = Json_util.string_default "id" cell "" in
          let cell = match Json_util.member "ports" cell with _ -> cell in
          let ports = match Json_util.member "ports" cell with Some (`Assoc f) -> f | _ -> [] in
          let set_port name v xs = List.map (fun (k, x) -> if k = name then (k, `Int v) else (k, x)) xs in
          let ports = set_port "xmpp_c2s" 19300 ports in
          let ports = set_port "msgboard" 19302 ports in
          let ports = set_port "dsh_web" 19301 ports in
          let ports = set_port "quota" 19303 ports in
          let cell = match cell with `Assoc f -> `Assoc (("ports", `Assoc ports) :: List.remove_assoc "ports" f) | _ -> cell in
          State_store.write_cell root cid cell;
          let j = Cell_lifecycle_service.start ~root ~cell_id:cid in
          if not (Json_util.bool_default "ok" j false) then fail "%s" (Yojson.Safe.to_string j);
          check (match State_store.read_cell root cid with Ok c -> Json_util.string_default "status" c "" = "active" | Error _ -> false) "active status";
          let j = Cell_lifecycle_service.stop ~root ~cell_id:cid in
          check (Json_util.bool_default "ok" j false) "stop ok";
          check (match State_store.read_cell root cid with Ok c -> Json_util.string_default "status" c "" = "stopped" | Error _ -> false) "stopped status";
          match old_path with Some p -> Unix.putenv "PATH" p | None -> ())

let () = List.iter (fun (name, f) -> try f (); print_endline ("ok - " ^ name) with e -> Printf.eprintf "FAIL - %s: %s\\n" name (Printexc.to_string e); exit 1) [ ("start/stop", test_start_stop) ]
