(** Pure cell health parsing and degradation contracts. *)

let parse_memory_pressure text =
  let lines = String.split_on_char '\n' text in
  match List.find_opt (fun l -> String.starts_with ~prefix:"some " l) lines with
  | None -> 0.0
  | Some line ->
      let toks = String.split_on_char ' ' line |> List.filter (fun s -> s <> "") in
      (match List.find_opt (fun t -> String.starts_with ~prefix:"avg10=" t) toks with
       | Some t -> (match float_of_string_opt (String.sub t 6 (String.length t - 6)) with Some f -> f | None -> 0.0)
       | None -> 0.0)

let parse_oom_kill text =
  String.split_on_char '\n' text
  |> List.find_opt (fun l -> String.starts_with ~prefix:"oom_kill " l)
  |> (fun o -> match o with None -> None | Some l -> match String.split_on_char ' ' l |> List.filter (fun s -> s <> "") with _ :: n :: _ -> int_of_string_opt n | _ -> None)
  |> Option.value ~default:0

let health ~memory_pressure ~oom_kill ~mirror_lag ~cgroup_available ~shared_budget =
  `Assoc
    [
      ("memory_pressure_avg10", `Float memory_pressure);
      ("oom_kill", `Int oom_kill);
      ("mirror_lag", `Int mirror_lag);
      ("cgroup_available", `Bool cgroup_available);
    ]
  |> fun base -> match shared_budget with Some b -> (match base with `Assoc f -> `Assoc (f @ [ ("shared_budget", b) ]) | _ -> base) | None -> base

let degraded ~memory_pressure ~oom_kill ~live ~shared_ok =
  (not live) || memory_pressure > 25.0 || oom_kill > 0 || not shared_ok

let state ~stored ~audit_verified_false ~mirror_lag ~degraded =
  if audit_verified_false || mirror_lag > 1000 then "QUARANTINED"
  else if stored = "active" && degraded then "DEGRADED"
  else stored

let live_from_pid ~pid_alive = List.exists pid_alive
