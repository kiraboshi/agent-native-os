(** P2 cell fleet status aggregation. *)

let runtime root = Filename.concat root "runtime"
let cells_root root = Filename.concat root "cells"

let tcp_probe ~host ~port =
  if host = "" || port <= 0 then false
  else
    try
      let fd = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
      Unix.setsockopt_float fd Unix.SO_RCVTIMEO 0.5;
      Unix.connect fd (Unix.ADDR_INET (Unix.inet_addr_of_string host, port));
      Unix.close fd; true
    with _ -> false

let bridge_interface_present () =
  let rc, _, _ = Cell_provision_service.run_command [| "/usr/bin/env"; "sh"; "-c"; "ip link show agentctl-cells0 >/dev/null 2>&1" |] in
  rc = 0

let status ~root =
  let dir = cells_root root in
  let cells = if Sys.file_exists dir && Sys.is_directory dir then Sys.readdir dir |> Array.to_list |> List.filter (fun id -> Sys.file_exists (Filename.concat dir id) && Sys.is_directory (Filename.concat dir id)) |> List.sort String.compare else [] in
  let entries : Yojson.Safe.t list = List.filter_map (fun id ->
      match State_store.read_cell root id with
      | Error _ -> None
      | Ok cell ->
          let cdir = State_store.cell_dir root id in
          let live = Cell_status.live_from_pidfiles ~cell_dir:cdir in
          let bridge = Cell_bridge_health_service.status ~path:(Cell_bridge_service.health_path root) in
          let gh = Json_util.string_default "gateway_host" cell "" in
          let gp = Json_util.int_default "gateway_port" cell 0 in
          let checks = `Assoc [ ("gateway", `Assoc [ ("host", `String gh); ("port", `Int gp); ("reachable", `Bool (tcp_probe ~host:gh ~port:gp)) ]); ("cells_bridge", `Bool (bridge_interface_present ())); ("bridge", bridge) ] in
          Some (`Assoc [ ("id", `String id); ("status", `String (Json_util.string_default "status" cell "unknown")); ("live", live); ("checks", checks) ] : Yojson.Safe.t)
  ) cells in
  `Assoc [ ("ok", `Bool true); ("cells", `List entries); ("count", `Int (List.length entries)) ]

let watch ~root ~interval ~max_ticks =
  let stop = ref false in
  Sys.set_signal Sys.sigterm (Sys.Signal_handle (fun _ -> stop := true));
  Sys.set_signal Sys.sigint (Sys.Signal_handle (fun _ -> stop := true));
  let rec loop n =
    if !stop || (max_ticks >= 0 && n >= max_ticks) then `Assoc [ ("ok", `Bool true); ("status", `String (if !stop then "stopped" else "running")) ]
    else (let _ = status ~root in Unix.sleepf interval; loop (n + 1))
  in
  loop 0
