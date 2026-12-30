(** Pure cgroup setup and limit contracts. *)

let default_limits ~cpus ~pids ~memory_mb =
  [ ("pids.max", string_of_int pids); ("memory.max", Printf.sprintf "%dM" memory_mb); ("cpu.max", Printf.sprintf "%d 100000" (cpus * 100000)) ]

let limit_env_override ~env ~name ~default = match List.assoc_opt name env with Some v when v <> "" -> v | _ -> default
let controller_available ~controllers ~controller = List.mem controller controllers
let limit_record ~value ~applied ~error = `Assoc (("value", `String value) :: ("applied", `Bool applied) :: (match error with Some e -> [ ("error", `String e) ] | None -> []))
let enabled_record ~path ~parent ~controllers ~limits = `Assoc [ ("enabled", `Bool true); ("path", `String path); ("parent", `String parent); ("controllers", `List (List.map (fun s -> `String s) controllers)); ("limits", `Assoc limits) ]
let unavailable_record ~reason ~tried = `Assoc [ ("enabled", `Bool false); ("reason", `String reason); ("tried", `List (List.map (fun s -> `String s) tried)) ]
let existing_enabled ~enabled ~path_exists = enabled && path_exists
let missing_controllers ~controllers = List.filter (fun c -> not (List.mem c controllers)) [ "cpu"; "memory"; "pids" ]
let cgroup_child ~parent ~session_id = Filename.concat parent ("agentctl-" ^ session_id)
