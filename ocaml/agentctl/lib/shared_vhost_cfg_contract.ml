(** Pure shared-vhost config/render contracts. *)

let shared_xmpp_dir ~runtime = Filename.concat runtime "xmpp-shared"
let data_dir ~runtime ~domain = Filename.concat (Filename.concat (shared_xmpp_dir ~runtime) "data") (Uri.pct_encode domain)
let vhost_include ~runtime ~cell_id = Filename.concat (Filename.concat (shared_xmpp_dir ~runtime) "vhosts") (cell_id ^ ".cfg.lua")
let shared_cfg ~runtime = Filename.concat (shared_xmpp_dir ~runtime) "prosody.cfg.lua"
let shared_pid ~runtime = Filename.concat (shared_xmpp_dir ~runtime) "prosody.pid"
let shared_log ~runtime = Filename.concat (shared_xmpp_dir ~runtime) "prosody.log"
let shared_out_log ~runtime = Filename.concat (shared_xmpp_dir ~runtime) "prosody.out.log"
let render_vhost_cfg ~domain ~cell_id ~data_dir ~accounts_max ~bytes_max = Printf.sprintf "VirtualHost \"%s\"\n  data_path = \"%s\"\n  modules_enabled = { \"roster\", \"saslauth\", \"mam\", \"offline\", \"cell_quota\" }\n  modules_disabled = { \"s2s\" }\n  cell_quota_accounts_max = %d\n  cell_quota_bytes_max = %d\n  cell_quota_data_dir = \"%s\"\nComponent \"conference.%s\" \"muc\"\n  name = \"Cell %s conferences\"\n" domain data_dir accounts_max bytes_max data_dir domain cell_id
let render_shared_cfg ~plugin_paths ~pidfile ~data_path ~log ~includes = let lines = [ "-- Shared-vhost Prosody config (agentctl cell comms shared-vhost)."; "-- One daemon; one VirtualHost per cell. Generated, never hand-edited."; "daemonize = false"; "run_as_root = true"; Printf.sprintf "plugin_paths = { \"%s\" }" plugin_paths; Printf.sprintf "pidfile = \"%s\"" pidfile; Printf.sprintf "data_path = \"%s\"" data_path; "interfaces = { \"127.0.0.1\" }"; "c2s_ports = { 5222 }"; "s2s_ports = {}"; "allow_unencrypted_plain_auth = true"; "c2s_require_encryption = false"; "modules_enabled = { \"roster\", \"saslauth\", \"mam\", \"offline\" }"; "modules_disabled = { \"s2s\" }"; Printf.sprintf "log = { info = \"%s\" }" log ] in String.concat "\n" (lines @ [ "" ] @ List.map (fun i -> Printf.sprintf "Include \"%s\"" i) includes) ^ "\n"
let shared_accounts_max = 50
let shared_bytes_max = 104857600
let shared_accounts_default = 50
let shared_bytes_default = 104857600
let shared_mode = "shared-vhost"
let shared_vhost_include_dir = "vhosts"
let shared_vhost_cfg_name = "prosody.cfg.lua"
let shared_vhost_out_log_name = "prosody.out.log"
let shared_vhost_c2s_port = 5222
let shared_vhost_interface = "127.0.0.1"
let shared_vhost_plugin_path = "spec/prosody-modules"
let shared_vhost_muc_component_prefix = "conference."
let shared_vhost_modules = [ "roster"; "saslauth"; "mam"; "offline"; "cell_quota" ]
let shared_vhost_modules_disabled = [ "s2s" ]
let shared_vhost_accounts_max_key = "shared_accounts_max"
let shared_vhost_bytes_max_key = "shared_bytes_max"
let shared_vhost_budget_key = "shared_budget"
let shared_vhost_mode_key = "mode"
let shared_vhost_xmpp_key = "xmpp"
let shared_vhost_domain_key = "domain"
let shared_vhost_cell_id_key = "id"
let shared_vhost_accounts_dir = "accounts"
let shared_vhost_accounts_suffix = ".dat"
let shared_vhost_accounts_max_field = "accounts_max"
let shared_vhost_bytes_max_field = "bytes_max"
let shared_vhost_over_field = "over"
let shared_vhost_reason_field = "reason"
let shared_vhost_reason_budget_exceeded = "budget_exceeded"
let shared_vhost_accounts_field = "accounts"
let shared_vhost_bytes_field = "bytes"
let shared_vhost_ok_field = "ok"
let shared_vhost_cell_field = "cell"
let shared_vhost_data_dir_field = "data_dir"
let shared_vhost_subcommands = [ "status"; "render"; "check"; "start"; "stop" ]
let shared_vhost_default_subcommand = "status"
let shared_vhost_error = "agentctl cell comms shared-vhost: status|render|check|start|stop"
let shared_vhost_status_response ~config ~cells ~count ~accounting ~budgets = `Assoc [ ("config", `String config); ("cells", `List (List.map (fun s -> `String s) cells)); ("count", `Int count); ("accounting", `List accounting); ("budgets", `List budgets) ]
let shared_vhost_already_running = `Assoc [ ("ok", `Bool true); ("already_running", `Bool true) ]
let shared_vhost_started ~pid ~config = `Assoc [ ("ok", `Bool true); ("pid", `Int pid); ("config", `String config) ]
let shared_vhost_stopped = `Assoc [ ("ok", `Bool true); ("stopped", `Bool true) ]
let shared_vhost_check_response ~ok ~prosody ~config ~shared_dir ~cells ~missing = `Assoc [ ("ok", `Bool ok); ("prosody", match prosody with Some p -> `String p | None -> `Null); ("config", `String config); ("shared_dir", `String shared_dir); ("cells", `List (List.map (fun s -> `String s) cells)); ("missing", `List (List.map (fun s -> `String s) missing)) ]
let shared_vhost_accounting ~cell_id ~data_dir ~accounts ~bytes = `Assoc [ ("cell", `String cell_id); ("data_dir", `String data_dir); ("accounts", `Int accounts); ("bytes", `Int bytes) ]
let shared_vhost_budget ~ok ~reason ~over ~accounts ~accounts_max ~bytes ~bytes_max = `Assoc [ ("ok", `Bool ok); ("reason", match reason with Some r -> `String r | None -> `Null); ("over", `List (List.map (fun s -> `String s) over)); ("accounts", `Int accounts); ("accounts_max", `Int accounts_max); ("bytes", `Int bytes); ("bytes_max", `Int bytes_max) ]
let shared_vhost_cells_from_json files = List.filter_map (fun (path, json) -> match Json_util.member "xmpp" json with Some (`Assoc f) -> (match List.assoc_opt "mode" f with Some (`String "shared-vhost") -> Some path | _ -> None) | _ -> None) files
let shared_vhost_data_files ~root ~files = List.filter (fun p -> String.length p >= String.length root && String.sub p 0 (String.length root) = root) files
let shared_vhost_check_missing = [ "prosody binary not found on PATH"; "shared data dir not writable: " ]
let shared_vhost_prosody_flag = "--config"
let shared_vhost_foreground_flag = "-F"
let shared_vhost_log_append = true
let shared_vhost_stop_signal = 15
let shared_vhost_check_exit_ok = 0
let shared_vhost_check_exit_fail = 1
let shared_vhost_start_exit_ok = 0
let shared_vhost_stop_exit_ok = 0
let shared_vhost_accounting_record_key = "shared_accounting"
let shared_vhost_budget_record_key = "shared_budget"
let shared_vhost_accounts_glob = "*.dat"
let shared_vhost_accounts_dir_name = "accounts"
let shared_vhost_data_path_suffix = "data"
let shared_vhost_plugin_paths_field = "plugin_paths"
let shared_vhost_pidfile_field = "pidfile"
let shared_vhost_data_path_field = "data_path"
let shared_vhost_log_field = "log"
let shared_vhost_include_prefix = "Include "
let shared_vhost_vhost_prefix = "VirtualHost "
let shared_vhost_component_prefix = "Component "
let shared_vhost_muc_name_prefix = "Cell "
let shared_vhost_muc_name_suffix = " conferences"
let shared_vhost_modules_enabled_key = "modules_enabled"
let shared_vhost_modules_disabled_key = "modules_disabled"
let shared_vhost_accounts_max_quota_key = "cell_quota_accounts_max"
let shared_vhost_bytes_max_quota_key = "cell_quota_bytes_max"
let shared_vhost_data_dir_quota_key = "cell_quota_data_dir"
let shared_vhost_data_path_key = "data_path"
let shared_vhost_daemonize_false = "daemonize = false"
let shared_vhost_run_as_root = "run_as_root = true"
let shared_vhost_interfaces_line = "interfaces = { \"127.0.0.1\" }"
let shared_vhost_c2s_ports_line = "c2s_ports = { 5222 }"
let shared_vhost_s2s_ports_line = "s2s_ports = {}"
let shared_vhost_allow_unencrypted = "allow_unencrypted_plain_auth = true"
let shared_vhost_require_encryption_false = "c2s_require_encryption = false"
let shared_vhost_render_status = "status"
let shared_vhost_render_render = "render"
let shared_vhost_render_check = "check"
let shared_vhost_render_start = "start"
let shared_vhost_render_stop = "stop"
let shared_vhost_default_status = "status"
let shared_vhost_config_name = "prosody.cfg.lua"
let shared_vhost_vhosts_name = "vhosts"
let shared_vhost_out_name = "prosody.out.log"
let shared_vhost_accounting_key = "accounting"
let shared_vhost_budgets_key = "budgets"
let shared_vhost_cells_key = "cells"
let shared_vhost_count_key = "count"
let shared_vhost_config_key = "config"
let shared_vhost_missing_key = "missing"
let shared_vhost_shared_dir_key = "shared_dir"
let shared_vhost_prosody_key = "prosody"
let shared_vhost_ok_key = "ok"
let shared_vhost_already_running_key = "already_running"
let shared_vhost_pid_key = "pid"
let shared_vhost_stopped_key = "stopped"
let shared_vhost_status_exit = 0
let shared_vhost_render_exit = 0
let shared_vhost_start_exit = 0
let shared_vhost_stop_exit = 0
let shared_vhost_check_exit = 0
let shared_vhost_accounting_exit = 0
let shared_vhost_cells_exit = 0
let shared_vhost_budget_exit = 0
