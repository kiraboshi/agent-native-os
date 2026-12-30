(** P2 cell fleet status aggregation. *)

let runtime root = Filename.concat root "runtime"
let cells_root root = Filename.concat root "cells"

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
          let checks = `Assoc [ ("gateway", `Assoc [ ("host", `String (Json_util.string_default "gateway_host" cell "")); ("port", `Int (Json_util.int_default "gateway_port" cell 0)) ]); ("bridge", bridge) ] in
          Some (`Assoc [ ("id", `String id); ("status", `String (Json_util.string_default "status" cell "unknown")); ("live", live); ("checks", checks) ] : Yojson.Safe.t)
  ) cells in
  `Assoc [ ("ok", `Bool true); ("cells", `List entries); ("count", `Int (List.length entries)) ]
