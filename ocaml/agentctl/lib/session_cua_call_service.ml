(** P2 top-level CUA tool call service. *)

let runtime root = Filename.concat root "runtime"

let find_binary name =
  let path = Option.value ~default:"/usr/bin:/bin" (Sys.getenv_opt "PATH") in
  String.split_on_char ':' path |> List.find_map (fun d -> let p = Filename.concat d name in if Sys.file_exists p && not (Sys.is_directory p) then Some p else None)

let parse_args json =
  try let j = Yojson.Safe.from_string json in match j with `Assoc _ -> Ok j | _ -> Error "agentctl: --args-json must be a JSON object" with _ -> Error "agentctl: invalid --args-json"

let run ~root ~sid ~tool ~args_json ~screenshot_out ~timeout =
  match State_store.read_session (runtime root) sid with
  | Error e -> Error e
  | Ok (_, data) ->
      let cua = Option.value ~default:"cua-driver" (find_binary "cua-driver") in
      let sock = match Json_util.string_default "cua_mode" data "" with "bounded" -> Filename.concat "/tmp" ("agentctl-" ^ sid ^ "-browser.sock") | _ -> Filename.concat "/tmp" ("agentctl-" ^ sid ^ ".sock") in
      let argv = [ cua; "call"; tool; args_json; "--socket"; sock ] @ (match screenshot_out with Some p -> [ "--screenshot-out-file"; p ] | None -> []) in
      let rc, out, err = Cell_provision_service.run_command (Array.of_list argv) in
      let _ = (timeout, err) in
      let body = if out <> "" then (try Yojson.Safe.from_string out with _ -> `Assoc [ ("raw_stdout", `String out) ]) else `Assoc [] in
      let res = match body with `Assoc f -> `Assoc (("_exit", `Int rc) :: List.remove_assoc "_exit" f) | _ -> `Assoc [ ("result", body); ("_exit", `Int rc) ] in
      Ok res
