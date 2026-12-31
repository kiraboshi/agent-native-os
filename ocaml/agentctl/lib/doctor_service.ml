(** P2 top-level doctor checks. *)

let find_binary name =
  let path = Option.value ~default:"/usr/bin:/bin" (Sys.getenv_opt "PATH") in
  String.split_on_char ':' path |> List.find_map (fun d -> let p = Filename.concat d name in if Sys.file_exists p && not (Sys.is_directory p) then Some p else None)

let check ~ok fields = `Assoc (("ok", `Bool ok) :: fields)

let run ~root =
  let runtime = Paths.runtime_of_root root in
  let stage = Option.value ~default:"/var/lib/agentctl-service" (Sys.getenv_opt "AGENTCTL_STAGE_DIR") in
  let manifest = Filename.concat stage "manifest.sha256" in
  let current = Filename.concat stage "current" in
  let missing = List.filter_map (fun b -> if find_binary b = None then Some b else None) [ "setpriv"; "unshare"; "nsenter"; "ip"; "useradd"; "groupadd" ] in
  let toolchain_ok = Sys.file_exists (Filename.concat current "bin") && Sys.is_directory (Filename.concat current "bin") in
  let toolchain_path = if Sys.file_exists current then (try Unix.realpath current with _ -> current) else "" in
  let bwrap = if toolchain_ok then Filename.concat (Filename.concat current "bin") "bwrap" else (match find_binary "bwrap" with Some p -> p | None -> "") in
  let bwrap = if bwrap <> "" && Sys.file_exists bwrap then bwrap else (match find_binary "bwrap" with Some p -> p | None -> "") in
  let bad = ref [] in
  let sessions =
    State_store.all_sessions runtime
    |> List.map (fun (id, data) ->
           let pids = match Json_util.member "pids" data with Some (`Assoc f) -> f | _ -> [] in
           let alive = List.filter_map (fun (k, v) -> match v with `Int pid -> Some (k, Exec.pid_alive pid) | _ -> None) pids in
           if Json_util.string_default "status" data "" = "running"
              && not (List.for_all (fun k -> List.assoc_opt k alive = Some true) [ "xvfb"; "wm"; "http"; "dbus"; "chrome"; "cua" ])
           then bad := id :: !bad;
           `Assoc
             [
               ("id", `String id);
               ("status", match Json_util.member "status" data with Some v -> v | None -> `Null);
               ("service_account", match Json_util.string_opt "service_account" data with Some a when a <> "" -> `String a | _ -> `Null);
               ("network_mode", `String (Json_util.string_default "network_mode" data "host"));
               ("alive", `Assoc (List.map (fun (k, a) -> (k, `Bool a)) alive));
             ])
  in
  let bad = List.rev !bad in
  let audits =
    (State_store.all_sessions runtime |> List.map (fun (id, _) -> Audit.verify_chain (State_store.session_audit_path runtime id)))
    @ [ Audit.verify_chain (Host_audit.audit_path runtime) ]
  in
  let checks =
    `Assoc
      [
        ("root", check ~ok:(Unix.geteuid () = 0) [ ("uid", `Int (Unix.geteuid ())) ]);
        ("stage_manifest", check ~ok:(Sys.file_exists manifest) [ ("path", `String manifest) ]);
        ("toolchain", check ~ok:toolchain_ok [ ("path", if toolchain_path = "" then `Null else `String toolchain_path) ]);
        ("isolation_binaries", `Assoc [ ("ok", `Bool (missing = [])); ("missing", `List (List.map (fun s -> `String s) missing)) ]);
        ("bwrap", check ~ok:(bwrap <> "" && Sys.file_exists bwrap) [ ("path", if bwrap = "" then `Null else `String bwrap) ]);
        ("systemd_task_unit", check ~ok:(Sys.file_exists "/etc/systemd/system/agentos-task@.service") []);
        ("sessions", `Assoc [ ("ok", `Bool (bad = [])); ("count", `Int (List.length sessions)); ("unhealthy", `List (List.map (fun s -> `String s) bad)); ("rows", `List sessions) ]);
        ("audit", `Assoc [ ("ok", `Bool (List.for_all (fun a -> Json_util.bool_default "ok" a false) audits)); ("results", `List audits) ]);
      ]
  in
  let required_ok = List.for_all (fun (_, v) -> match v with `Assoc f -> (match List.assoc_opt "ok" f with Some (`Bool b) -> b | _ -> true) | _ -> true) (match checks with `Assoc f -> f | _ -> []) in
  `Assoc [ ("ok", `Bool required_ok); ("checks", checks) ]
