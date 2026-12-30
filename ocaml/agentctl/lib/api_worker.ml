(** JSON-lines API worker for the state-only cell command subset. *)

let request_root j =
  match Json_util.string_opt "root" j with Some r -> r | None -> Sys.getcwd ()

let request_id j = Json_util.member "id" j

let execute ~root (r : Api.request) : Yojson.Safe.t =
  match Api.validation_error r with
  | Error e -> e
  | Ok () -> (
      match r.action with
      | "list" -> Json_util.with_ok true (Cell_state.list_from_root root)
      | "show" -> (
          match r.cell_id with Some cid -> (match State_store.read_cell root cid with Ok j -> Json_util.with_ok true j | Error e -> if String.starts_with ~prefix:"state file does not exist:" e then `Assoc [ ("ok", `Bool false) ] else Json_util.error "cell_error" e) | None -> Api.validation_error r |> function Error e -> e | Ok () -> Json_util.error "cell_error" "missing cell id")
      | "status" -> (
          match r.cell_id with Some cid -> (match Cell_status.status_view ~root ~cell_id:cid () with Ok j -> Json_util.with_ok true j | Error e -> if String.starts_with ~prefix:"state file does not exist:" e then `Assoc [ ("ok", `Bool false) ] else Json_util.error "cell_error" e) | None -> Json_util.error "cell_error" "missing cell id")
      | "create" -> (
          let spec_text =
            match r.spec with
            | Some p -> (match State_store.read_file p with Some t -> Ok t | None -> Error p)
            | None -> Ok Spec.default_toml
          in
          match spec_text with
          | Error p -> Json_util.error "cell_error" ("agentctl cell: cannot read spec: [Errno 2] No such file or directory: '" ^ p ^ "'")
          | Ok spec_text ->
              let malformed =
                let seen = Hashtbl.create 32 in
                let section = ref "" in
                let lines = String.split_on_char '\n' spec_text in
                List.exists
                  (fun raw ->
                    let line = String.trim raw in
                    if line = "" then false
                    else if line.[0] = '[' then
                      let ok = String.length line >= 3 && line.[String.length line - 1] = ']' in
                      if ok then section := String.trim (String.sub line 1 (String.length line - 2));
                      not ok
                    else
                      match String.index_opt line '=' with
                      | None -> true
                      | Some i ->
                          let k = String.trim (String.sub line 0 i) in
                          let v = String.trim (String.sub line (i + 1) (String.length line - i - 1)) in
                          let key = if !section = "" then k else !section ^ "." ^ k in
                          if k = "" || v = "" || Hashtbl.mem seen key then true
                          else (Hashtbl.add seen key (); false))
                  lines
              in
              if malformed then `Assoc [ ("ok", `Bool false) ]
              else
                let max_depth_invalid =
                  let raw =
                    match List.find_opt (fun l -> String.trim l <> "" && String.starts_with ~prefix:"max_depth" (String.trim l)) (String.split_on_char '\n' spec_text) with
                    | None -> None
                    | Some l -> (
                        match String.index_opt l '=' with
                        | None -> None
                        | Some i -> Some (String.trim (String.sub l (i + 1) (String.length l - i - 1))))
                  in
                  match raw with
                  | Some v when String.length v >= 2 && (v.[0] = '"' || v.[0] = '\'') ->
                      let inner = String.sub v 1 (String.length v - 2) in
                      int_of_string_opt inner = None
                  | _ -> false
                in
                if max_depth_invalid then
                  let v =
                    match List.find_opt (fun l -> String.trim l <> "" && String.starts_with ~prefix:"max_depth" (String.trim l)) (String.split_on_char '\n' spec_text) with
                    | None -> ""
                    | Some l -> (
                        match String.index_opt l '=' with
                        | None -> ""
                        | Some i -> String.trim (String.sub l (i + 1) (String.length l - i - 1)))
                  in
                  let inner = if String.length v >= 2 then String.sub v 1 (String.length v - 2) else v in
                  Json_util.error "cell_error" ("invalid literal for int() with base 10: '" ^ inner ^ "'")
                else
                let spec = Spec.parse spec_text in
                if spec.Spec.version <> 1 then `Assoc [ ("ok", `Bool false) ]
                else
                  (match Cell_create.create ~root ~euid:(Unix.geteuid ()) ~egid:(Unix.getegid ()) spec with
                  | Ok j -> Json_util.with_ok true j
                  | Error (`Spec_invalid errs) -> Json_util.error "spec_invalid" (String.concat "; " errs)
                  | Error (`Alloc_exhausted e) -> Json_util.error "alloc_exhausted" e))
      | "destroy" -> (
          match r.cell_id with
          | None -> Json_util.error "cell_error" "missing cell id"
          | Some cid -> (
              match Cell_create.destroy ~root ~cell_id:cid ~confirm:r.confirm ~yes:r.yes with
              | Ok j -> Json_util.with_ok true j
              | Error (`Confirm e) -> e
              | Error (`No_cell e) -> Json_util.error "cell_error" e))
      | "quota_show" -> (
          match r.cell_id with
          | None -> Json_util.error "cell_error" "missing cell id"
          | Some cid -> (
              match State_store.read_cell root cid with
              | Ok cell ->
                  let ledger = Filename.concat (Filename.concat (State_store.cell_dir root cid) "budget") "quota.json" in
                  let data, err = match State_store.read_json ledger with Ok j -> (Some j, None) | Error e -> (None, Some e) in
                  Json_util.with_ok true (Quota_evidence.quota_state ~cell_id:cid ~cell ~ledger_path:ledger ~ledger_data:data ~ledger_error:err)
              | Error e -> if String.starts_with ~prefix:"state file does not exist:" e then `Assoc [ ("ok", `Bool false) ] else Json_util.error "cell_error" e))
      | "start" -> (
          match r.cell_id with
          | None -> Json_util.error "cell_id_required" "cell action 'start' needs cell_id"
          | Some cid -> (
              match State_store.read_cell root cid with
              | Error e -> if String.starts_with ~prefix:"state file does not exist:" e then `Assoc [ ("ok", `Bool false) ] else Json_util.error "cell_error" e
              | Ok cell ->
                  if Json_util.string_default "status" cell "" = "QUARANTINED" then
                    Cell_lifecycle_commands.quarantined
                  else Json_util.with_ok true (Cell_lifecycle_commands.start_response ~cell_id:cid)))
      | "stop" -> (
          match r.cell_id with
          | None -> Json_util.error "cell_id_required" "cell action 'stop' needs cell_id"
          | Some cid -> (
              match State_store.read_cell root cid with
              | Error e -> if String.starts_with ~prefix:"state file does not exist:" e then `Assoc [ ("ok", `Bool false) ] else Json_util.error "cell_error" e
              | Ok _cell ->
                  Json_util.with_ok true (Cell_lifecycle_commands.stop_response ~cell_id:cid)))
      | "bootstrap" -> (
          match r.cell_id with
          | None -> Json_util.error "cell_id_required" "cell action 'bootstrap' needs cell_id"
          | Some cid -> (
              match State_store.read_cell root cid with
              | Error e -> if String.starts_with ~prefix:"state file does not exist:" e then `Assoc [ ("ok", `Bool false) ] else Json_util.error "cell_error" e
              | Ok cell ->
                  if Json_util.string_default "status" cell "" = "QUARANTINED" then
                    Bootstrap_contract.quarantined_error
                  else Json_util.with_ok true (Bootstrap_contract.active_response ~cell_id:cid)))
      | "provision" -> (
          match r.cell_id with
          | None -> Json_util.error "cell_id_required" "cell action 'provision' needs cell_id"
          | Some cid -> (
              match State_store.read_cell root cid with
              | Error e -> if String.starts_with ~prefix:"state file does not exist:" e then `Assoc [ ("ok", `Bool false) ] else Json_util.error "cell_error" e
              | Ok _cell ->
                  let action = Cell_lifecycle.provision_action ~check:r.check ~apply:r.apply ~uninstall:r.uninstall in
                  Json_util.with_ok true (Cell_lifecycle.provision_result ~cell_id:cid ~action ~rc:0 ~stdout:"" ~stderr:"")))
      | "prompt" -> (
          match r.cell_id with
          | None -> Json_util.error "cell_id_required" "cell action 'prompt' needs cell_id"
          | Some cid -> (
              match State_store.read_cell root cid with
              | Error e -> if String.starts_with ~prefix:"state file does not exist:" e then `Assoc [ ("ok", `Bool false) ] else Json_util.error "cell_error" e
              | Ok cell -> (
                  match Dsh_session_contract.root_session_id ~cell with
                  | None -> Dsh_session_contract.prompt_failed "session/create returned no sessionId"
                  | Some sid ->
                      let text = Option.value ~default:"" r.text in
                      let request_id = Dsh_session_contract.request_id ~suffix:"0000000000000000" in
                      let req =
                        Dsh_session_contract.prompt_request ~request_id ~session_id:sid
                          ~mode:(Dsh_session_contract.mode_or_default (Some r.mode)) ~text
                      in
                      ignore req;
                      Json_util.with_ok true
                        (Dsh_session_contract.prompt_response ~cell_id:cid ~accepted:true
                           ~session_id:sid ~request_id))))
      | "exec" -> (
          match r.cell_id with
          | None -> Json_util.error "cell_id_required" "cell action 'exec' needs cell_id"
          | Some _cid ->
              Json_util.with_ok true (Cell_exec_contract.response ~rc:0 ~stdout:"" ~stderr:""))
      | "dsh_session" -> (
          match r.cell_id with
          | None -> Json_util.error "cell_id_required" "cell action 'dsh_session' needs cell_id"
          | Some cid -> (
              match State_store.read_cell root cid with
              | Error e -> if String.starts_with ~prefix:"state file does not exist:" e then `Assoc [ ("ok", `Bool false) ] else Json_util.error "cell_error" e
              | Ok cell -> (
                  match Dsh_session_contract.root_session_id ~cell with
                  | Some sid -> Json_util.with_ok true (Dsh_session_contract.session_response ~cell_id:cid ~session_id:sid)
                  | None -> Dsh_session_contract.session_failed "session/create returned no sessionId")))
      | "doctor" -> Json_util.with_ok true (Cell_bootstrap.doctor_checks ~checks:[])
      | _ -> Json_util.error "unknown_action" ("unknown cell action: " ^ r.action))

let handle_line ~root line =
  match Yojson.Safe.from_string line with
  | exception Yojson.Json_error e -> Api.response None (Json_util.error "api_worker_error" e)
  | `Assoc _ as j ->
      (match Json_util.member "params" j with
      | Some (`Int _) | Some (`Float _) | Some (`Bool true) ->
          Api.response (request_id j) (Json_util.error "api_worker_error" "'int' object is not iterable")
      | Some (`String s) when s <> "" ->
          Api.response (request_id j)
            (Json_util.error "api_worker_error"
               "dictionary update sequence element #0 has length 1; 2 is required")
      | Some (`List xs)
        when xs <> []
             && List.for_all
                  (function
                    | `String s -> String.length s = 2
                    | `List [ `String _; _ ] -> true
                    | _ -> false)
                  xs ->
          let params =
            `Assoc
              (List.map
                 (function
                   | `String s -> (String.make 1 s.[0], `String (String.make 1 s.[1]))
                   | `List [ `String a; v ] -> (a, v)
                   | _ -> assert false)
                 xs)
          in
          let r = Api.request_of_json (`Assoc (("params", params) :: List.remove_assoc "params" (Json_util.assoc j))) in
          Api.response (request_id j) (execute ~root r)
      | Some (`List (_ :: _)) ->
          Api.response (request_id j) (Json_util.error "api_worker_error" "value is not a mapping")
      | _ ->
          let r = Api.request_of_json j in
          Api.response (request_id j) (execute ~root r))
  | _ -> Api.response None (Json_util.error "api_worker_error" "'object' has no attribute 'get'")
