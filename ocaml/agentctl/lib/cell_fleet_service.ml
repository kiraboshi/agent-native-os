(** P2 cell fleet status aggregation. *)

let runtime root = Paths.runtime_of_root root
let cells_root root = Filename.concat root "cells"

let tcp_probe ~host ~port = Net_probe.tcp_open ~host ~port ~timeout:0.5

let bridge_interface_present () =
  let rc, _, _ = Cell_provision_service.run_command [| "/usr/bin/env"; "sh"; "-c"; "ip link show agentctl-cells0 >/dev/null 2>&1" |] in
  rc = 0

let status ?(cgroup_root = "/sys/fs/cgroup") ~root () =
  let dir = cells_root root in
  let runtime = runtime root in
  let cells =
    if Sys.file_exists dir && Sys.is_directory dir then
      Sys.readdir dir |> Array.to_list
      |> List.filter (fun id -> Sys.file_exists (Filename.concat dir id) && Sys.is_directory (Filename.concat dir id))
      |> List.sort String.compare
    else []
  in
  let rows : Yojson.Safe.t list =
    List.filter_map
      (fun id ->
        match State_store.read_cell root id with
        | Error _ -> None
        | Ok cell ->
            let cdir = State_store.cell_dir root id in
            let cgroup = match Json_util.member "cgroup" cell with Some (`Assoc f) -> Json_util.string_opt "path" (`Assoc f) | _ -> None in
            let cg_path = match cgroup with Some rel -> Cell_status.cgroup_dir ~cgroup_root ~rel | None -> None in
            let health = Cell_status.health ~cell_dir:cdir ~cgroup_path:cg_path ~runtime ~cell in
            let health_json = Cell_state.health_json health in
            Some (Cell_lifecycle.fleet_row ~cell ~health:health_json))
      cells
  in
  Cell_lifecycle.fleet_view rows

let watch ~root ~interval ~max_ticks =
  let stop = ref false in
  Sys.set_signal Sys.sigterm (Sys.Signal_handle (fun _ -> stop := true));
  Sys.set_signal Sys.sigint (Sys.Signal_handle (fun _ -> stop := true));
  let rec loop n =
    if !stop || (max_ticks >= 0 && n >= max_ticks) then `Assoc [ ("ok", `Bool true); ("status", `String (if !stop then "stopped" else "running")) ]
    else (let _ = status ~root () in Unix.sleepf interval; loop (n + 1))
  in
  loop 0
