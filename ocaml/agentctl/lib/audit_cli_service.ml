(** P2 top-level audit verify/tail CLI service. *)

let runtime root = Paths.runtime_of_root root
let host_audit_path root = Host_audit.audit_path (runtime root)

let session_audit_path root sid = State_store.session_audit_path (runtime root) sid

let verify ~root ~session ~all ~central =
  if not all && not central then
    let sid = match session with Some s -> s | None -> (match Session_store.newest_session_id (runtime root) with Some s -> s | None -> "") in
    Audit.verify_chain (session_audit_path root sid)
  else
  let paths =
    (if all then
       State_store.all_sessions (runtime root) |> List.map (fun (sid, _) -> session_audit_path root sid)
     else [])
    @ (if central || all then [ host_audit_path root ] else [])
    @ (match session with Some sid when not all -> [ session_audit_path root sid ] | _ -> [])
  in
  let results = List.map Audit.verify_chain paths in
  let ok = List.for_all (fun r -> Json_util.bool_default "ok" r false) results in
  `Assoc [ ("results", `List results); ("ok", `Bool ok) ]

let tail ~root ~session ~central ~agent ~n =
  let path =
    if central then host_audit_path root
    else match session with Some sid -> session_audit_path root sid | None -> (match Session_store.newest_session_id (runtime root) with Some s -> session_audit_path root s | None -> host_audit_path root)
  in
  Audit_commands.tail_lines ~path ~n ~agent
