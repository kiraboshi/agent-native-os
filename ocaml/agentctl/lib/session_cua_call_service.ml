(** P2 top-level CUA tool call service (Python cmd_cua / Session.cua_call parity). *)

let runtime root = Paths.runtime_of_root root

let parse_args json =
  try let j = Yojson.Safe.from_string json in match j with `Assoc _ -> Ok j | _ -> Error "agentctl: --args-json must be a JSON object" with _ -> Error "agentctl: invalid --args-json"

let run ~root ~sid ~tool ~args_json ~screenshot_out ~timeout =
  match State_store.read_session (runtime root) sid with
  | Error e -> Error e
  | Ok (_, data) ->
      (match parse_args args_json with
      | Error e -> Error e
      | Ok args ->
          let screenshot_out = Option.map (fun p -> try Unix.realpath p with _ -> p) screenshot_out in
          let screenshot_out =
            match screenshot_out with
            | Some p ->
                let dir = Filename.dirname p in
                State_store.rec_mkdir dir;
                (* Only hand over directories the controller owns. *)
                let root_abs = try Unix.realpath root with _ -> root in
                let sdir = try Unix.realpath (State_store.session_dir (runtime root) sid) with _ -> State_store.session_dir (runtime root) sid in
                let under parent child = String.length child > String.length parent && String.sub child 0 (String.length parent) = parent && child.[String.length parent] = '/' in
                if under (Filename.concat root_abs "evidence") dir || under sdir dir then (
                  match Json_util.member "service_account" data with
                  | Some (`String name) when name <> "" -> (match Session_credentials_service.lookup ~name with Ok (uid, gid) -> (try Unix.chown dir uid gid with _ -> ()) | Error _ -> ())
                  | _ -> ());
                Some p
            | None -> None
          in
          let res = Demo_cua.cua_call ~root ~sid ~data ~tool ~args ~timeout ?screenshot_out () in
          Ok res)

let exit_code (res : Yojson.Safe.t) =
  let ex = Json_util.int_default "_exit" res 1 in
  let refused = match Json_util.member "refusal" res with Some (`Null) | None -> false | Some _ -> true in
  if ex = 0 && not refused then 0 else 1
