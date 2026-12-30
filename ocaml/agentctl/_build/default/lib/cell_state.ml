(** Pure cell record and health calculations. *)

type health = {
  memory_pressure_avg10 : float;
  oom_kill : int;
  mirror_lag : int;
  cgroup_available : bool;
}

let empty_health = { memory_pressure_avg10 = 0.0; oom_kill = 0; mirror_lag = 0; cgroup_available = false }

let read_json path = match Yojson.Safe.from_file path with j -> Ok j | exception Yojson.Json_error e -> Error e

let write_json path j =
  let tmp = path ^ ".tmp" in
  Yojson.Safe.to_file tmp j;
  Sys.rename tmp path

let string_field k j = match j with `Assoc f -> (match List.assoc_opt k f with Some (`String s) -> Some s | _ -> None) | _ -> None
let int_field k j = match j with `Assoc f -> (match List.assoc_opt k f with Some (`Int i) -> Some i | _ -> None) | _ -> None

let state_of_cell (cell : Yojson.Safe.t) (live : bool) (health : health) : string =
  let stored = match string_field "status" cell with Some s -> s | None -> "created" in
  let audit_failed =
    match cell with
    | `Assoc f -> (match List.assoc_opt "audit" f with Some (`Assoc a) -> List.assoc_opt "verified" a = Some (`Bool false) | _ -> false)
    | _ -> false
  in
  if audit_failed || health.mirror_lag > 1000 then "QUARANTINED"
  else if stored = "active" && (not live || health.memory_pressure_avg10 > 25. || health.oom_kill > 0) then "DEGRADED"
  else stored

let health_json (h : health) : Yojson.Safe.t =
  `Assoc
    [
      ("memory_pressure_avg10", `Float h.memory_pressure_avg10);
      ("oom_kill", `Int h.oom_kill);
      ("mirror_lag", `Int h.mirror_lag);
      ("cgroup_available", `Bool h.cgroup_available);
    ]
