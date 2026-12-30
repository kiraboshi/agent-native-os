(** Pure doctor check response contracts. *)

let stage_manifest_check ~path ~exists = `Assoc [ ("ok", `Bool exists); ("path", `String path) ]
let toolchain_check ~ok ~path = `Assoc [ ("ok", `Bool ok); ("path", match path with Some p -> `String p | None -> `Null) ]
let isolation_binaries_check ~missing = `Assoc [ ("ok", `Bool (missing = [])); ("missing", `List (List.map (fun s -> `String s) missing)) ]
let bwrap_check ~path ~exists = `Assoc [ ("ok", `Bool exists); ("path", match path with Some p -> `String p | None -> `Null) ]
let systemd_unit_check ~exists = `Assoc [ ("ok", `Bool exists) ]
let sessions_check ~rows ~unhealthy = `Assoc [ ("ok", `Bool (unhealthy = [])); ("count", `Int (List.length rows)); ("unhealthy", `List (List.map (fun s -> `String s) unhealthy)); ("rows", `List rows) ]
let audit_check ~results = `Assoc [ ("ok", `Bool (List.for_all (fun a -> Json_util.bool_default "ok" a false) results)); ("results", `List results) ]
let doctor_result ~ok ~checks = `Assoc [ ("ok", `Bool ok); ("checks", checks) ]
let exit_code ~ok = if ok then 0 else 1
let required_isolation_binaries = [ "setpriv"; "unshare"; "nsenter"; "ip"; "useradd"; "groupadd" ]
