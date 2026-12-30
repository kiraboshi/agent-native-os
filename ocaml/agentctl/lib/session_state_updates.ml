(** Pure session runtime state-update contracts. *)

let set_field key value (s : Yojson.Safe.t) = match s with `Assoc f -> `Assoc ((key, value) :: List.remove_assoc key f) | _ -> s
let set_status status s = set_field "status" (`String status) s
let set_pid name pid s =
  let pids = match Json_util.member "pids" s with Some (`Assoc f) -> f | _ -> [] in
  set_field "pids" (`Assoc ((name, `Int pid) :: List.remove_assoc name pids)) s
let set_cgroup record s = set_field "cgroup" record s
let set_egress record s = set_field "egress_policy" record s
let set_chrome_version version s = set_field "chrome_version" version s
let set_cua_mode mode s = set_field "cua_mode" (`String mode) s
let set_cua_window_id window_id s = set_field "cua_window_id" (`Int window_id) s
let set_atspi enabled s = set_field "atspi" (`Bool enabled) s
let stopped_at timestamp s = set_field "stopped_at" (`String timestamp) s
let starting s = set_status "starting" s
let running s = set_status "running" s
let failed s = set_status "failed" s
let stopped s = set_status "stopped" s
let pids_list s = match Json_util.member "pids" s with Some (`Assoc f) -> f | _ -> []
