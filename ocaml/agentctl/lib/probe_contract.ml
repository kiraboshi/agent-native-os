(** Pure wait/probe contract helpers. *)

let default_wait_timeout = 15.0
let default_wait_interval = 0.2
let port_connect_timeout = 0.5
let port_bind_host = "127.0.0.1"
let port_bind_reuseaddr = true
let wait_success = true
let wait_exception_ignored = true
let port_open_result ~connected = connected
let port_free_result ~bound = bound
let netns_probe_argv ~nsenter ~python ~netns_pid ~port = [ nsenter; Printf.sprintf "--net=/proc/%d/ns/net" netns_pid; python; "-c"; "probe"; string_of_int port ]
let http_json_default_timeout = 2.0
let wait_elapsed ~now ~deadline = now < deadline
