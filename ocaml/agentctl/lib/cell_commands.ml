(** Pure command-level cell behavior for state-only operations. *)

let gc_view ~(now : string) ~(cells : (string * Yojson.Safe.t) list) ~(dry_run : bool) : Yojson.Safe.t =
  let reaps =
    List.filter_map
      (fun (cid, cell) ->
        let exp = match Json_util.member "lifecycle" cell with Some l -> Json_util.string_opt "expires_at" l | None -> None in
        let reason =
          match exp with
          | Some e when e <= now -> Some "ttl_expired"
          | _ -> if Json_util.string_default "status" cell "" = "bootstrap_failed" then Some "bootstrap_failed" else None
        in
        match reason with Some r -> Some (`Assoc [ ("cell", `String cid); ("reason", `String r) ]) | None -> None)
      cells
  in
  `Assoc [ ("dry_run", `Bool dry_run); ("reap", `List reaps) ]

let init_spec_response ~path = `Assoc [ ("ok", `Bool true); ("spec", `String path) ]

let destroy_response ~cell_id = `Assoc [ ("ok", `Bool true); ("destroyed", `String cell_id); ("evidence_kept", `Bool true) ]

let destroy_confirmation ~cell_id ~confirm ~yes =
  if yes || confirm = Some cell_id then Ok ()
  else Error (Json_util.error "confirm_required" (Printf.sprintf "destroy needs --confirm %s (or --json --yes)" cell_id))

let cell_health_from_files ~(cgroup_path : string option) ~(mirror_lag : int) : Cell_state.health =
  let cg_available = match cgroup_path with Some p -> Sys.file_exists p && Sys.is_directory p | None -> false in
  { Cell_state.memory_pressure_avg10 = 0.0; oom_kill = 0; mirror_lag; cgroup_available = cg_available; shared_budget = None }
