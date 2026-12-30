(** Pure session path and pid-file contracts. *)

let home dir = Filename.concat dir "home"
let xauthority dir = Filename.concat (home dir) ".Xauthority"
let cua_socket id = "/tmp/agentctl-" ^ id ^ ".sock"
let cua_browser_socket id = "/tmp/agentctl-" ^ id ^ "-browser.sock"
let tmp_dir id = "/tmp/agentctl-" ^ id ^ "-tmp"
let dbus_socket id = "/tmp/agentctl-" ^ id ^ "-dbus.sock"
let logs_dir dir = Filename.concat dir "logs"
let pid_file dir name = Filename.concat (logs_dir dir) (name ^ ".pid")
let dbus_pid_file dir = pid_file dir "dbus"
let atspi_pid_file dir = pid_file dir "atspi"
let cua_pid_file dir = pid_file dir "cua"
let cua_browser_pid_file dir = pid_file dir "cua-browser"
let manifest_path dir = Filename.concat dir "capability-manifest.json"
let desktop_manifest_path dir = Filename.concat dir "desktop-capability-manifest.json"
let chrome_profile dir = Filename.concat dir "chrome-profile"
let state_path dir = Filename.concat dir "state.json"
let display data = Printf.sprintf ":%d" (Json_util.int_default "display" data 0)
let cgroup_path data = match Json_util.member "cgroup" data with Some (`Assoc f) -> (match List.assoc_opt "enabled" f, List.assoc_opt "path" f with Some (`Bool true), Some (`String p) -> if Sys.file_exists p && Sys.is_directory p then Some p else None | _ -> None) | _ -> None
