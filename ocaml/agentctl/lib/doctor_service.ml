(** P2 top-level doctor checks. *)

let find_binary name =
  let path = Option.value ~default:"/usr/bin:/bin" (Sys.getenv_opt "PATH") in
  String.split_on_char ':' path |> List.find_map (fun d -> let p = Filename.concat d name in if Sys.file_exists p && not (Sys.is_directory p) then Some p else None)

let check ~ok fields = `Assoc (("ok", `Bool ok) :: fields)

let run ~root =
  let runtime = Filename.concat root "runtime" in
  let stage = Option.value ~default:"/var/lib/agentctl-service" (Sys.getenv_opt "AGENTCTL_STAGE_DIR") in
  let manifest = Filename.concat stage "manifest.sha256" in
  let current = Filename.concat stage "current" in
  let missing = List.filter_map (fun b -> if find_binary b = None then Some b else None) [ "setpriv"; "unshare"; "nsenter"; "ip"; "useradd"; "groupadd" ] in
  let sessions = State_store.all_sessions runtime |> List.map (fun (id, data) -> `Assoc [ ("id", `String id); ("status", match Json_util.member "status" data with Some v -> v | None -> `Null); ("network_mode", `String (Json_util.string_default "network_mode" data "host")) ]) in
  let checks =
    `Assoc
      [
        ("root", check ~ok:(Unix.geteuid () = 0) [ ("uid", `Int (Unix.geteuid ())) ]);
        ("stage_manifest", check ~ok:(Sys.file_exists manifest) [ ("path", `String manifest) ]);
        ("toolchain", check ~ok:(Sys.file_exists (Filename.concat current "bin")) [ ("path", `String current) ]);
        ("isolation_binaries", `Assoc [ ("ok", `Bool (missing = [])); ("missing", `List (List.map (fun s -> `String s) missing)) ]);
        ("bwrap", check ~ok:(find_binary "bwrap" <> None) [ ("path", match find_binary "bwrap" with Some p -> `String p | None -> `Null) ]);
        ("systemd_task_unit", check ~ok:(Sys.file_exists "/etc/systemd/system/agentos-task@.service") []);
        ("sessions", `Assoc [ ("ok", `Bool true); ("count", `Int (List.length sessions)); ("rows", `List sessions) ]);
      ]
  in
  let required_ok = List.for_all (fun (_, v) -> match v with `Assoc f -> (match List.assoc_opt "ok" f with Some (`Bool b) -> b | _ -> true) | _ -> true) (match checks with `Assoc f -> f | _ -> []) in
  `Assoc [ ("ok", `Bool required_ok); ("checks", checks) ]
