(** Pure global CLI option resolution contracts. *)

let effective_service_account ~cli ~env = match cli with Some s when String.trim s <> "" -> Some s | _ -> env

let global_paths ~root ~runtime_dir ~host ~stage_dir = `Assoc [ ("root", match root with Some r -> `String r | None -> `Null); ("runtime_dir", match runtime_dir with Some r -> `String r | None -> `Null); ("host", match host with Some h -> `String h | None -> `Null); ("stage_dir", match stage_dir with Some s -> `String s | None -> `Null) ]

let global_options = [ "--host"; "--root"; "--runtime-dir"; "--stage-dir"; "--json" ]
let cell_prompt_modes = [ "queue"; "steer" ]
let valid_prompt_mode = function "queue" | "steer" -> true | _ -> false
let default_prompt_mode = "queue"
let watch_interval ~value = match float_of_string_opt value with Some f when f > 0.0 -> f | _ -> 2.0
let default_interval = 2.0
let configure_order = [ "root"; "runtime_dir"; "host"; "stage_dir" ]
