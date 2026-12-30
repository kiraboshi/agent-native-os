(** Pure mirror lag throttle state contracts. *)

let max_records = 10_000
let max_bytes = 256 * 1024 * 1024
let spool_dir ~cell_dir = Filename.concat (Filename.concat cell_dir "mirror") "spool"
let is_json_name name = Filename.check_suffix name ".json"
let spool_files ~cell_dir = let d = spool_dir ~cell_dir in if Sys.file_exists d && Sys.is_directory d then Sys.readdir d |> Array.to_list |> List.filter is_json_name |> List.sort String.compare else []
let state ~records ~bytes = `Assoc [ ("records", `Int records); ("bytes", `Int bytes); ("throttled", `Bool (records > max_records || bytes > max_bytes)); ("max_records", `Int max_records); ("max_bytes", `Int max_bytes) ]
let throttled ~records ~bytes = records > max_records || bytes > max_bytes
let audit_detail ~records ~bytes = state ~records ~bytes
let action = "mirror.lag"
let default_records = 0
let default_bytes = 0
let json_suffix = ".json"
let is_over_limit = throttled
let state_of_files ~cell_dir = let files = spool_files ~cell_dir in let bytes = List.fold_left (fun acc name -> let p = Filename.concat (spool_dir ~cell_dir) name in try acc + (Unix.stat p).Unix.st_size with Unix.Unix_error _ -> acc) 0 files in state ~records:(List.length files) ~bytes
