(** P2 top-level audit verify/tail CLI service. *)

let runtime root = Paths.runtime_of_root root
let host_audit_path root = Host_audit.audit_path (runtime root)

let session_audit_path root sid = State_store.session_audit_path (runtime root) sid

let resolve_session ~root ~session =
  match session with
  | Some sid ->
      if Sys.file_exists (State_store.session_state_path (runtime root) sid) then Ok sid
      else Error ("agentctl: no such session: " ^ sid)
  | None -> (
      match Session_store.newest_session_id (runtime root) with
      | Some sid -> Ok sid
      | None -> Error "agentctl: no session exists; run `agentctl create` first")

let verify ~root ~session ~all ~central =
  if not all && not central then
    match resolve_session ~root ~session with
    | Error e -> Error e
    | Ok sid -> Ok (Audit.verify_chain (session_audit_path root sid))
  else
  let ok_result r = Ok r in
  let paths =
    (if all then
       State_store.all_sessions (runtime root) |> List.map (fun (sid, _) -> session_audit_path root sid)
     else [])
    @ (if central || all then [ host_audit_path root ] else [])
    @ (match session with Some sid when not all -> [ session_audit_path root sid ] | _ -> [])
  in
  let results = List.map Audit.verify_chain paths in
  let ok = List.for_all (fun r -> Json_util.bool_default "ok" r false) results in
  ok_result (`Assoc [ ("results", `List results); ("ok", `Bool ok) ])

let tail ~root ~session ~central ~agent ~n =
  if central then Ok (Audit_commands.tail_lines ~path:(host_audit_path root) ~n ~agent)
  else
    match resolve_session ~root ~session with
    | Error e -> Error e
    | Ok sid -> Ok (Audit_commands.tail_lines ~path:(session_audit_path root sid) ~n ~agent)
