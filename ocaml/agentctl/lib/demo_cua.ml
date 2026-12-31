(** CUA tool call helper for the session demo (Python Session.cua_call parity). *)

let runtime root = Paths.runtime_of_root root

let find_binary name =
  let path = Option.value ~default:"/usr/bin:/bin" (Sys.getenv_opt "PATH") in
  String.split_on_char ':' path |> List.find_map (fun d -> let p = Filename.concat d name in if Sys.file_exists p && not (Sys.is_directory p) then Some p else None)

let read_all fd =
  let buf = Buffer.create 1024 in
  let tmp = Bytes.create 4096 in
  let rec loop () = let n = Unix.read fd tmp 0 4096 in if n = 0 then Buffer.contents buf else (Buffer.add_subbytes buf tmp 0 n; loop ()) in
  loop ()

let run_cmd ~argv ~env ~timeout =
  let devnull = Unix.openfile "/dev/null" [ Unix.O_RDONLY ] 0 in
  let out_r, out_w = Unix.pipe () in
  let err_r, err_w = Unix.pipe () in
  let a = Array.of_list argv in
  let pid =
    try Unix.create_process_env a.(0) a (Array.of_list (List.map (fun (k, v) -> k ^ "=" ^ v) env)) devnull out_w err_w
    with Unix.Unix_error (e, _, _) -> (try Unix.close out_r with _ -> ()); (try Unix.close err_r with _ -> ()); (try Unix.close devnull with _ -> ()); (try Unix.close out_w with _ -> ()); (try Unix.close err_w with _ -> ()); raise (Unix.Unix_error (e, "create_process", a.(0)))
  in
  (try Unix.close out_w with _ -> ()); (try Unix.close err_w with _ -> ()); (try Unix.close devnull with _ -> ());
  let deadline = Unix.gettimeofday () +. timeout in
  let rec wait () = match Unix.waitpid [ Unix.WNOHANG ] pid with
    | 0, _ -> if Unix.gettimeofday () >= deadline then ((try Unix.kill pid Sys.sigkill with _ -> ()); ignore (Unix.waitpid [] pid); 124) else (Unix.sleepf 0.05; wait ())
    | _, Unix.WEXITED rc -> rc
    | _, _ -> 1
  in
  let rc = wait () in
  let out = read_all out_r in
  let err = read_all err_r in
  (try Unix.close out_r with _ -> ()); (try Unix.close err_r with _ -> ());
  (rc, out, err)

let cua_call ~root ~sid ~data ~tool ~(args : Yojson.Safe.t) ?(timeout = 60.0) ?screenshot_out ?socket_path () =
  if not (Session_commands.is_allowed_tool tool) then (
    let refusal = `Assoc [ ("code", `String "tool_not_allowlisted"); ("message", `String (Printf.sprintf "tool '%s' is not in the controller allowlist" tool)) ] in
    ignore (Audit_store.append_session_detail root sid ~event:"cua_tool_refused"(`Assoc [ ("tool", `String tool); ("reason", `String (Printf.sprintf "tool '%s' is not in the controller allowlist" tool)) ]));
    `Assoc [ ("refusal", refusal); ("status", `String "refused"); ("refused", `Bool true); ("_exit", `Int 1) ])
  else (
    let bounded = Json_util.string_default "cua_mode" data "" = "bounded" in
    let sock =
      match socket_path with
      | Some s -> s
      | None ->
          if bounded then (if List.mem tool Session_commands.browser_tools then Printf.sprintf "/tmp/agentctl-%s-browser.sock" sid else Printf.sprintf "/tmp/agentctl-%s.sock" sid)
          else Printf.sprintf "/tmp/agentctl-%s.sock" sid
    in
    let cua = Option.value ~default:"cua-driver" (find_binary "cua-driver") in
    let env = Session_start_service.base_env (runtime root) sid data in
    let env = List.map (fun (k, v) -> (k, v)) env in
    let argv =
      [ cua; "call"; tool; Yojson.Safe.to_string args ]
      @ (match screenshot_out with Some p -> [ "--screenshot-out-file"; p ] | None -> [])
      @ [ "--socket"; sock ]
    in
    let rc, out, err = run_cmd ~argv ~env ~timeout in
    let out = String.trim out in
    let parsed =
      if out = "" then `Assoc []
      else (try Yojson.Safe.from_string out with _ -> `Assoc [ ("raw_stdout", `String out) ])
    in
    let res = match parsed with `Assoc f -> `Assoc (("_exit", `Int rc) :: List.remove_assoc "_exit" f) | other -> `Assoc [ ("result", other); ("_exit", `Int rc) ] in
    let err = String.trim err in
    let res =
      if err <> "" then
        let res = match res with `Assoc f -> `Assoc (f @ [ ("_stderr", `String err) ]) | _ -> res in
        let has_refusal = match Json_util.member "refusal" res with Some v -> v <> `Null | None -> false in
        if rc <> 0 && not has_refusal && (String.contains err 'P' && (try ignore (Str.search_forward (Str.regexp_string "Permission denied") err 0); true with Not_found -> false) || (try ignore (Str.search_forward (Str.regexp_string "outside the capability manifest") err 0); true with Not_found -> false)) then
          match res with `Assoc f -> `Assoc (f @ [ ("refusal", `Assoc [ ("message", `String err) ]); ("refused", `Bool true) ]) | _ -> res
        else res
      else res
    in
    ignore (Audit_store.append_session_detail root sid ~event:"cua_call"(`Assoc [ ("tool", `String tool); ("args", args); ("exit", `Int rc); ("socket", `String sock); ("refused", `Bool (Json_util.bool_default "refused" res false)); ("status", match Json_util.member "status" res with Some v -> v | None -> `Null) ]));
    res)

let refusal_of (r : Yojson.Safe.t) =
  match Json_util.member "refusal" r with
  | Some (`Null) | None -> None
  | Some v -> Some v

let refusal_message (r : Yojson.Safe.t) =
  match refusal_of r with
  | None -> None
  | Some (`Assoc f) -> (match List.assoc_opt "message" f with Some (`String m) -> Some m | _ -> Some (Yojson.Safe.to_string (`Assoc f)))
  | Some v -> Some (Yojson.Safe.to_string v)
