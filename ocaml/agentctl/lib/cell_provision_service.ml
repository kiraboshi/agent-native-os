(** P2 real cell provisioning wrapper. *)

let run_command argv =
  let out_r, out_w = Unix.pipe () in
  let err_r, err_w = Unix.pipe () in
  let devnull = Unix.openfile "/dev/null" [ Unix.O_RDONLY ] 0 in
  let pid = Unix.create_process argv.(0) argv devnull out_w err_w in
  List.iter (fun fd -> try Unix.close fd with _ -> ()) [ out_w; err_w; devnull ];
  let read fd = let b = Buffer.create 1024 in let chunk = Bytes.create 1024 in let rec loop () = match Unix.read fd chunk 0 1024 with 0 -> () | n -> Buffer.add_subbytes b chunk 0 n; loop () in loop (); Buffer.contents b in
  let out = read out_r in let err = read err_r in
  (try Unix.close out_r with _ -> ()); (try Unix.close err_r with _ -> ());
  let _, status = Unix.waitpid [] pid in
  let rc = match status with Unix.WEXITED n -> n | Unix.WSIGNALED n -> 128 + n | Unix.WSTOPPED n -> 128 + n in
  (rc, String.trim out, String.trim err)

let run_command_env argv env =
  let out_r, out_w = Unix.pipe () in
  let err_r, err_w = Unix.pipe () in
  let devnull = Unix.openfile "/dev/null" [ Unix.O_RDONLY ] 0 in
  let pid = Unix.create_process_env argv.(0) argv env devnull out_w err_w in
  List.iter (fun fd -> try Unix.close fd with _ -> ()) [ out_w; err_w; devnull ];
  let read fd = let b = Buffer.create 1024 in let chunk = Bytes.create 1024 in let rec loop () = match Unix.read fd chunk 0 1024 with 0 -> () | n -> Buffer.add_subbytes b chunk 0 n; loop () in loop (); Buffer.contents b in
  let out = read out_r in let err = read err_r in
  (try Unix.close out_r with _ -> ()); (try Unix.close err_r with _ -> ());
  let _, status = Unix.waitpid [] pid in
  let rc = match status with Unix.WEXITED n -> n | Unix.WSIGNALED n -> 128 + n | Unix.WSTOPPED n -> 128 + n in
  (rc, String.trim out, String.trim err)

let script_path () =
  let checkout = Option.value ~default:(Sys.getcwd ()) (Sys.getenv_opt "AGENTCTL_CHECKOUT") in
  Filename.concat checkout "scripts/provision-cell.sh"

let run ~root ~cell_id ~mode =
  match State_store.read_cell root cell_id with
  | Error e -> Json_util.error "no_such_cell" e
  | Ok cell ->
      let script = script_path () in
      if not (Sys.file_exists script) then Cell_provision_contract.script_missing_error ~script
      else
        let check = mode = "check" || mode = "default" in
        let uninstall = mode = "uninstall" in
        let flag = if check then "--check" else if uninstall then "--uninstall" else "--apply" in
        let rc, stdout, stderr = run_command [| script; flag; "--cell"; cell_id |] in
        if check then (
          if rc = 0 && Json_util.string_default "status" cell "" = "created" then
            State_store.write_cell root cell_id (Cell_provision_contract.apply_state_update ~cell ~rc ~uninstall:false ~tier:(Json_util.string_default "tier" cell "same-uid") ~active:false ~cgroup_applied:false ~seccomp_supported:false);
          Cell_provision_contract.check_response_with_access ~cell_id ~check:(rc = 0) ~rc ~stdout ~stderr ~access_fields:(Cell_provision_access_service.access_fields ~cell_id ~cell))
        else (
          if rc = 0 && not uninstall then (
            let updated = Cell_provision_contract.apply_state_update ~cell ~rc ~uninstall:false ~tier:(Json_util.string_default "tier" cell "same-uid") ~active:false ~cgroup_applied:false ~seccomp_supported:false in
            State_store.write_cell root cell_id updated;
            ignore (Audit_store.append_cell root cell_id ~action:"cell.provision" ~detail:(`Assoc [ ("action", `String "apply") ])));
          Cell_provision_contract.apply_response ~cell_id ~applied:(rc = 0) ~rc ~stdout ~stderr)
