(** Pure shared Prosody rendering and accounting contracts. *)

let vhost_snippet ~domain ~data_dir ~accounts_max ~bytes_max ~cell_id =
  Printf.sprintf "VirtualHost %S\n  data_path = %S\n  modules_enabled = { \"roster\", \"saslauth\", \"mam\", \"offline\", \"cell_quota\" }\n  modules_disabled = { \"s2s\" }\n  cell_quota_accounts_max = %d\n  cell_quota_bytes_max = %d\n  cell_quota_data_dir = %S\nComponent \"conference.%s\" \"muc\"\n  name = %S\n" domain data_dir accounts_max bytes_max data_dir domain ("Cell " ^ cell_id ^ " conferences")
let shared_cfg_header ~plugin_paths ~shared_dir =
  [ "-- Shared-vhost Prosody config (agentctl cell comms shared-vhost)."; "-- One daemon; one VirtualHost per cell. Generated, never hand-edited."; "daemonize = false"; "run_as_root = true"; Printf.sprintf "plugin_paths = { %S }" plugin_paths; Printf.sprintf "pidfile = %S" (Filename.concat shared_dir "prosody.pid"); Printf.sprintf "data_path = %S" (Filename.concat shared_dir "data"); "interfaces = { \"127.0.0.1\" }"; "c2s_ports = { 5222 }"; "s2s_ports = {}"; "allow_unencrypted_plain_auth = true"; "c2s_require_encryption = false"; "modules_enabled = { \"roster\", \"saslauth\", \"mam\", \"offline\" }"; "modules_disabled = { \"s2s\" }"; Printf.sprintf "log = { info = %S }" (Filename.concat shared_dir "prosody.log") ]
let include_line path = Printf.sprintf "Include %S" path
let shared_cfg ~plugin_paths ~shared_dir ~includes = String.concat "\n" (shared_cfg_header ~plugin_paths ~shared_dir @ List.map include_line includes) ^ "\n"
let accounting ~cell_id ~data_dir ~accounts ~bytes = `Assoc [ ("cell", `String cell_id); ("data_dir", `String data_dir); ("accounts", `Int accounts); ("bytes", `Int bytes) ]
let budget ~accounts ~accounts_max ~bytes ~bytes_max = let over = (if accounts_max > 0 && accounts > accounts_max then [ "accounts" ] else []) @ (if bytes_max > 0 && bytes > bytes_max then [ "bytes" ] else []) in `Assoc [ ("ok", `Bool (over = [])); ("reason", if over = [] then `Null else `String "budget_exceeded"); ("over", `List (List.map (fun s -> `String s) over)); ("accounts", `Int accounts); ("accounts_max", `Int accounts_max); ("bytes", `Int bytes); ("bytes_max", `Int bytes_max) ]
let shared_mode ~xmpp = Json_util.string_opt "mode" xmpp = Some "shared-vhost"
let accounts_dat_suffix = ".dat"
let accounts_dir_name = "accounts"
let prosody_cfg_name = "prosody.cfg.lua"
let shared_cfg_name = "prosody.cfg.lua"
let vhost_include_prefix = "Include "
let config_comment_prefix = "-- "
let shared_bind_host = "127.0.0.1"
let shared_c2s_port = 5222
let default_accounts_max = 50
let default_bytes_max = 100 * 1024 * 1024
