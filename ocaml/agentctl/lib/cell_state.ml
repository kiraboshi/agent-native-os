(** Pure cell record and health calculations. *)

type health = {
  memory_pressure_avg10 : float;
  oom_kill : int;
  mirror_lag : int;
  cgroup_available : bool;
  shared_budget : Yojson.Safe.t option;
}

let empty_health =
  { memory_pressure_avg10 = 0.0; oom_kill = 0; mirror_lag = 0;
    cgroup_available = false; shared_budget = None }

let read_json path =
  match Yojson.Safe.from_file path with
  | j -> Ok j
  | exception Yojson.Json_error e -> Error e
  | exception Sys_error e -> Error e

let write_json path j =
  let tmp = path ^ ".tmp" in
  Yojson.Safe.to_file tmp j;
  Sys.rename tmp path

let string_field k j =
  match j with `Assoc f -> (match List.assoc_opt k f with Some (`String s) -> Some s | _ -> None) | _ -> None

let int_field k j =
  match j with `Assoc f -> (match List.assoc_opt k f with Some (`Int i) -> Some i | _ -> None) | _ -> None

let list_summary (cell : Yojson.Safe.t) : Yojson.Safe.t =
  let keys = [ "id"; "tier"; "status"; "created_at"; "index"; "port_base"; "display_base" ] in
  `Assoc
    (List.map
       (fun k -> (k, match Json_util.member k cell with Some v -> v | None -> `Null))
       keys)

let list_from_root (root : string) : Yojson.Safe.t =
  let dir = Filename.concat root "cells" in
  let entries =
    if Sys.file_exists dir && Sys.is_directory dir then
      Sys.readdir dir |> Array.to_list |> List.sort String.compare
    else []
  in
  let cells =
    List.filter_map
      (fun name ->
        let p = Filename.concat (Filename.concat dir name) "cell.json" in
        if Sys.file_exists p then
          match read_json p with Ok j -> Some (list_summary j) | Error _ -> None
        else None)
      entries
  in
  `Assoc [ ("cells", `List cells) ]

let state_of_cell (cell : Yojson.Safe.t) (live : bool) (health : health) : string =
  let stored = match string_field "status" cell with Some s -> s | None -> "created" in
  let audit_failed =
    match cell with
    | `Assoc f -> (match List.assoc_opt "audit" f with Some (`Assoc a) -> List.assoc_opt "verified" a = Some (`Bool false) | _ -> false)
    | _ -> false
  in
  let shared_ok =
    match health.shared_budget with
    | Some (`Assoc f) -> (match List.assoc_opt "ok" f with Some (`Bool b) -> b | _ -> true)
    | _ -> true
  in
  if audit_failed || health.mirror_lag > 1000 then "QUARANTINED"
  else if stored = "active" && (not live || health.memory_pressure_avg10 > 25. || health.oom_kill > 0 || not shared_ok) then "DEGRADED"
  else stored

let health_json (h : health) : Yojson.Safe.t =
  let base =
    [
      ("memory_pressure_avg10", `Float h.memory_pressure_avg10);
      ("oom_kill", `Int h.oom_kill);
      ("mirror_lag", `Int h.mirror_lag);
      ("cgroup_available", `Bool h.cgroup_available);
    ]
  in
  let fields = match h.shared_budget with Some j -> base @ [ ("shared_budget", j) ] | None -> base in
  `Assoc fields

let status_view ~(cell_id : string) ~(cell : Yojson.Safe.t) ~(live : Yojson.Safe.t) ~(health : health) : Yojson.Safe.t =
  let live_bool =
    match live with
    | `Assoc f -> List.exists (fun (_, v) -> match v with `Int _ -> true | _ -> false) f
    | _ -> false
  in
  let mirror_integrity =
    match cell with
    | `Assoc f -> (match List.assoc_opt "mirror" f with Some (`Assoc m) -> Json_util.string_default "integrity" (`Assoc m) "" | _ -> "")
    | _ -> ""
  in
  let ports = match Json_util.member "ports" cell with Some v -> v | None -> `Assoc [] in
  let domain =
    match Json_util.member "xmpp" cell with
    | Some (`Assoc x) -> Json_util.string_default "domain" (`Assoc x) ""
    | _ -> ""
  in
  `Assoc
    [
      ("cell_id", `String cell_id);
      ("state", `String (state_of_cell cell live_bool health));
      ("live", live);
      ("tier", `String (Json_util.string_default "tier" cell "same-uid"));
      ("mirror_integrity", `String mirror_integrity);
      ("isolation_caveat", match Json_util.member "isolation_caveat" cell with Some v -> v | None -> `Null);
      ("isolation", match Json_util.member "isolation" cell with Some v -> v | None -> `Null);
      ("cgroup", match Json_util.member "cgroup" cell with Some v -> v | None -> `Null);
      ("health", health_json health);
      ("ports", ports);
      ("xmpp_domain", `String domain);
      ("budget", `Assoc [ ("ok", `Bool true); ("requested_sessions", `Int 1) ]);
    ]
