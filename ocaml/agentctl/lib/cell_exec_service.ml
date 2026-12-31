(** P2 one-shot cell exec using the host executor. *)

let read_all fd =
  let buf = Buffer.create 4096 in
  let chunk = Bytes.create 4096 in
  let rec loop () =
    match Unix.read fd chunk 0 4096 with
    | 0 -> Buffer.contents buf
    | n -> Buffer.add_subbytes buf chunk 0 n; loop ()
    | exception Unix.Unix_error (Unix.EINTR, _, _) -> loop ()
  in
  loop ()

let run_raw ~argv ~env =
  let env_arr = Array.of_list (List.map (fun (k, v) -> k ^ "=" ^ v) env) in
  let devnull = Unix.openfile "/dev/null" [ Unix.O_RDONLY ] 0 in
  let pid =
    match argv with
    | [] -> Unix.close devnull; failwith "empty command"
    | prog :: _ -> Unix.create_process_env prog (Array.of_list argv) env_arr devnull Unix.stdout Unix.stderr
  in
  (try Unix.close devnull with _ -> ());
  let _, status = Unix.waitpid [] pid in
  match status with Unix.WEXITED n -> n | Unix.WSIGNALED n -> 128 + n | Unix.WSTOPPED n -> 128 + n

let run ~root ~cell_id ~cmd =
  match State_store.read_cell root cell_id with
  | Error e -> Json_util.error "no_such_cell" e
  | Ok cell ->
      if cmd = [] then Cell_exec_contract.missing_error
      else (
        let argv = Cell_lifecycle_service.isolated_argv ~cell_id ~cell cmd in
        let env = Cell_lifecycle_service.base_env ~root ~cell_id ~cell in
        let env_arr = Array.of_list (List.map (fun (k, v) -> k ^ "=" ^ v) env) in
        let out_r, out_w = Unix.pipe () in
        let err_r, err_w = Unix.pipe () in
        let devnull = Unix.openfile "/dev/null" [ Unix.O_RDONLY ] 0 in
        let pid =
          try
            match argv with
            | [] -> failwith "empty command"
            | prog :: _ -> Unix.create_process_env prog (Array.of_list argv) env_arr devnull out_w err_w
          with e ->
            (try Unix.close out_r with _ -> ());
            (try Unix.close out_w with _ -> ());
            (try Unix.close err_r with _ -> ());
            (try Unix.close err_w with _ -> ());
            (try Unix.close devnull with _ -> ());
            raise e
        in
        (try Unix.close out_w with _ -> ());
        (try Unix.close err_w with _ -> ());
        (try Unix.close devnull with _ -> ());
        let out = read_all out_r in
        let err = read_all err_r in
        (try Unix.close out_r with _ -> ());
        (try Unix.close err_r with _ -> ());
        let _, status = Unix.waitpid [] pid in
        let rc = match status with Unix.WEXITED n -> n | Unix.WSIGNALED n -> 128 + n | Unix.WSTOPPED n -> 128 + n in
        ignore (Audit_store.append_cell root cell_id ~action:"cell.exec" ~detail:(Cell_exec_contract.audit_detail ~cmd ~rc));
        Cell_exec_contract.response ~rc ~stdout:out ~stderr:err)
