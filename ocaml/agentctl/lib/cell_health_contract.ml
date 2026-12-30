(** Pure cell health parsing contracts. *)

let parse_pressure text = let lines = String.split_on_char '\n' text in let avg = ref 0.0 in List.iter (fun line -> if String.length line >= 5 && String.sub line 0 5 = "some " then List.iter (fun tok -> if String.length tok >= 6 && String.sub tok 0 6 = "avg10=" then (try avg := float_of_string (String.sub tok 6 (String.length tok - 6)) with _ -> ())) (String.split_on_char ' ' line)) lines; !avg
let parse_oom_kill text = let lines = String.split_on_char '\n' text in let out = ref 0 in List.iter (fun line -> if String.length line >= 9 && String.sub line 0 9 = "oom_kill " then (try out := int_of_string (List.nth (String.split_on_char ' ' (String.trim line)) 1) with _ -> ())) lines; !out
let parse_mirror_lag names = let seqs = List.filter_map (fun n -> try Some (int_of_string (String.sub n 0 (String.length n - 5))) with _ -> None) names in match List.sort compare seqs with [] -> 0 | xs -> max 0 (List.nth xs (List.length xs - 1) - List.length xs)
let default_health = `Assoc [ ("memory_pressure_avg10", `Float 0.0); ("oom_kill", `Int 0); ("mirror_lag", `Int 0); ("cgroup_available", `Bool false) ]
let health ~pressure ~oom_kill ~mirror_lag ~cgroup_available ~shared_budget = `Assoc [ ("memory_pressure_avg10", `Float pressure); ("oom_kill", `Int oom_kill); ("mirror_lag", `Int mirror_lag); ("cgroup_available", `Bool cgroup_available); ("shared_budget", match shared_budget with Some v -> v | None -> `Null) ]
let pressure_file = "memory.pressure"
let events_file = "memory.events"
let spool_json_suffix = ".json"
let cgroup_available_default = false
let mirror_lag_threshold = 1000
let memory_pressure_degraded = 25.0
let oom_kill_degraded = 0
let shared_budget_field = "shared_budget"
let health_fields = [ "memory_pressure_avg10"; "oom_kill"; "mirror_lag"; "cgroup_available" ]
