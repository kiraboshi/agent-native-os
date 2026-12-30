(** Pure approval UI/display and request timeout contracts. *)

let normalize_display = function Some s -> String.trim s | None -> ":0"
let refuses_agent_display ~display ~session_displays = List.exists (fun d -> normalize_display (Some d) = display) session_displays
let request_timeout ~ttl = ttl + 10
let max_ttl = 3600
let min_ttl = 1
let request_ttl ttl = max min_ttl (min ttl max_ttl)
let request_exit ~ok = if ok then 0 else 1
let request_timeout_default = 20
let ui_mode ~no_gui = not no_gui
let agent_default = "agent"
