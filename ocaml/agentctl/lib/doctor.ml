(** Pure doctor and identity views for the agentctl controller. *)

let identity ~root ~runtime ~uid ~host_id ~session =
  let base =
    [
      ("host_id", match host_id with Some h -> `String h | None -> `Null);
      ("root", `String root);
      ("runtime", `String runtime);
      ("uid", `Int uid);
    ]
  in
  match session with
  | None -> `Assoc (base @ [ ("session", `Null); ("service_account", `Null) ])
  | Some s ->
      let fields =
        match Json_util.member "status" s with
        | Some v -> [ ("session", `String (Json_util.string_default "id" s "")); ("status", v) ]
        | None -> [ ("session", `String (Json_util.string_default "id" s "")) ]
      in
      `Assoc
        (base @ fields
        @ [
            ("service_account", match Json_util.string_opt "service_account" s with Some a -> `String a | None -> `Null);
            ("network_mode", `String (Json_util.string_default "network_mode" s "host"));
            ("fail_closed", `Bool (Json_util.bool_default "fail_closed" s false));
            ("cua_mode", `String (Json_util.string_default "cua_mode" s "standard"));
          ])

let session_rows ~sessions =
  List.map
    (fun s ->
      let id = Json_util.string_default "id" s "" in
      let alive = match Json_util.member "pids" s with Some (`Assoc p) -> List.map (fun (k, v) -> (k, match v with `Int pid -> Exec.pid_alive pid | _ -> false)) p | _ -> [] in
      let alive_json = `Assoc (List.map (fun (k, v) -> (k, `Bool v)) alive) in
      let unhealthy = Json_util.string_default "status" s "" = "running"
        && not (List.for_all (fun (k, v) -> if List.mem k [ "xvfb"; "wm"; "http"; "dbus"; "chrome"; "cua" ] then v else true) alive) in
      (`Assoc
         [
           ("id", `String id);
           ("status", match Json_util.member "status" s with Some v -> v | None -> `Null);
           ("service_account", match Json_util.string_opt "service_account" s with Some a -> `String a | None -> `Null);
           ("network_mode", `String (Json_util.string_default "network_mode" s "host"));
           ("alive", alive_json);
         ]),
      unhealthy)
    sessions

let doctor ~uid ~stage_dir ~isolation_binaries ~bwrap_path ~systemd_unit ~sessions ~audit_results =
  let rows, bad = List.split (session_rows ~sessions) in
  let missing = List.filter (fun b -> not (Sys.file_exists (Filename.concat (Filename.concat stage_dir "bin") b))) isolation_binaries in
  let checks =
    [
      ("root", `Assoc [ ("ok", `Bool (uid = 0)); ("uid", `Int uid) ]);
      ("stage_manifest", `Assoc [ ("ok", `Bool (Sys.file_exists (Filename.concat stage_dir "manifest.sha256"))); ("path", `String (Filename.concat stage_dir "manifest.sha256")) ]);
      ("toolchain", `Assoc [ ("ok", `Bool (Sys.file_exists (Filename.concat stage_dir "current/bin"))); ("path", match (try Some (Unix.realpath (Filename.concat stage_dir "current")) with _ -> None) with Some p -> `String p | None -> `Null) ]);
      ("isolation_binaries", `Assoc [ ("ok", `Bool (missing = [])); ("missing", `List (List.map (fun s -> `String s) missing)) ]);
      ("bwrap", `Assoc [ ("ok", `Bool (match bwrap_path with Some p -> Sys.file_exists p | None -> false)); ("path", match bwrap_path with Some p -> `String p | None -> `Null) ]);
      ("systemd_task_unit", `Assoc [ ("ok", `Bool systemd_unit) ]);
      ("sessions", `Assoc [ ("ok", `Bool (bad = [])); ("count", `Int (List.length rows)); ("unhealthy", `List (List.filter_map (fun (row, is_bad) -> if is_bad then Some (`String (Json_util.string_default "id" row "")) else None) (List.combine rows bad))); ("rows", `List rows) ]);
      ("audit", `Assoc [ ("ok", `Bool (List.for_all (fun a -> Json_util.bool_default "ok" a false) audit_results)); ("results", `List audit_results) ]);
    ]
  in
  `Assoc [ ("ok", `Bool (List.for_all (fun (_, v) -> Json_util.bool_default "ok" v false) checks)); ("checks", `Assoc checks) ]


let doctor_binaries ~paths =
  let missing = List.filter (fun b -> match List.assoc_opt b paths with Some None -> true | Some (Some p) -> not (Sys.file_exists p) | None -> true) [ "setpriv"; "unshare"; "nsenter"; "ip"; "useradd"; "groupadd" ] in
  `Assoc [ ("ok", `Bool (missing = [])); ("missing", `List (List.map (fun s -> `String s) missing)) ]

let doctor_sessions ~sessions =
  let rows, bad = List.split (session_rows ~sessions) in
  `Assoc
    [
      ("ok", `Bool (not (List.exists (fun b -> b) bad)));
      ("count", `Int (List.length rows));
      ("unhealthy", `List (List.filter_map (fun (row, is_bad) -> if is_bad then Some (`String (Json_util.string_default "id" row "")) else None) (List.combine rows bad)));
      ("rows", `List rows);
    ]

let doctor_ok checks = List.for_all (fun (_, v) -> Json_util.bool_default "ok" v false) checks
let doctor_response checks = `Assoc [ ("ok", `Bool (doctor_ok checks)); ("checks", `Assoc checks) ]
