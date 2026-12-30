(** Pure shared-vhost accounting and process contracts. *)

let accounting_record ~cell_id ~data_dir ~accounts ~bytes = `Assoc [ ("cell", `String cell_id); ("data_dir", `String data_dir); ("accounts", `Int accounts); ("bytes", `Int bytes) ]
let budget_record ~accounts ~accounts_max ~bytes ~bytes_max = let over = (if accounts_max > 0 && accounts > accounts_max then [ "accounts" ] else []) @ (if bytes_max > 0 && bytes > bytes_max then [ "bytes" ] else []) in `Assoc [ ("ok", `Bool (over = [])); ("reason", if over = [] then `Null else `String "budget_exceeded"); ("over", `List (List.map (fun s -> `String s) over)); ("accounts", `Int accounts); ("accounts_max", `Int accounts_max); ("bytes", `Int bytes); ("bytes_max", `Int bytes_max) ]
let accounts_dir data_dir = Filename.concat data_dir "accounts"
let accounts_dat_pattern = ".dat"
let accounting_files ~data_dir = let d = accounts_dir data_dir in if Sys.file_exists d && Sys.is_directory d then Sys.readdir d |> Array.to_list |> List.filter (fun n -> Filename.check_suffix n accounts_dat_pattern) |> List.length else 0
let is_shared_cell ~xmpp = Json_util.string_opt "mode" xmpp = Some "shared-vhost"
let default_accounts_max = 50
let default_bytes_max = 100 * 1024 * 1024
let budget_reason = "budget_exceeded"
let shared_mode_value = "shared-vhost"
let accounting_field = "shared_accounting"
let budget_field = "shared_budget"
let max_scan_depth = 1000
let byte_accounting = "sum file sizes"
let data_dir_name = "data"
let accounts_dir_name = "accounts"
let accounts_suffix = ".dat"
let status_subcommands = [ "status"; "render"; "check"; "start"; "stop" ]
let default_subcommand = "status"
let prosody_pid_name = "prosody.pid"
let prosody_log_name = "prosody.log"
let prosody_out_log_name = "prosody.out.log"
let shared_cfg_name = "prosody.cfg.lua"
let write_test_name = ".write-test"
let stop_signal = 15
let pid_alive_signal = 0
let start_new_session = true
let stdout_append = true
let stdin_devnull = true
