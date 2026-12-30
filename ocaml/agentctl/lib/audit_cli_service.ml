(** P2 top-level audit verify/tail CLI service. *)

let runtime root = Filename.concat root "runtime"
let host_audit_path root = Host_audit.audit_path (runtime root)

let session_audit_path root sid = State_store.session_audit_path (runtime root) sid

let verify ~root ~session ~all ~central =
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
  let path = if central then host_audit_path root else match session with Some sid -> session_audit_path root sid | None -> host_audit_path root in
  let lines = Audit_commands.tail_lines ~path ~n ~agent in
  `Assoc [ ("path", `String path); ("lines", `List (List.map (fun l -> `String l) lines)) ]
