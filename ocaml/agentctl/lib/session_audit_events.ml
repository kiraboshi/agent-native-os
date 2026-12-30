(** Pure session audit event record contracts. *)

let event name fields = `Assoc (("event", `String name) :: fields)
let session_created ~id ~display ~cdp_port ~http_port = event "session_created" [ ("id", `String id); ("display", `Int display); ("cdp_port", `Int cdp_port); ("http_port", `Int http_port) ]
let session_started ~pids = event "session_started" [ ("pids", `Assoc (List.map (fun (k, v) -> (k, `Int v)) pids)) ]
let session_stopped ~pids = event "session_stopped" [ ("pids", `Assoc (List.map (fun (k, v) -> (k, `Int v)) pids)) ]
let cgroup_created ~path ~parent ~controllers ~limits = event "cgroup_created" [ ("path", `String path); ("parent", `String parent); ("controllers", `List (List.map (fun s -> `String s) controllers)); ("limits", limits) ]
let cgroup_unavailable ~reason = event "cgroup_unavailable" [ ("reason", `String reason) ]
let network_isolated ~pid ~namespace = event "network_isolated" [ ("pid", `Int pid); ("namespace", `String namespace); ("mode", `String "isolated"); ("loopback", `Bool true) ]
let xvfb_started ~pid ~display ~screen ~xauthority = event "xvfb_started" [ ("pid", `Int pid); ("display", `String display); ("screen", `String screen); ("xauthority", `String xauthority) ]
let wm_started ~pid ~wm ~display = event "wm_started" [ ("pid", `Int pid); ("wm", `String wm); ("display", `String display) ]
let http_started ~pid ~port ~root = event "http_started" [ ("pid", `Int pid); ("port", `Int port); ("root", `String root) ]
let dbus_started ~pid ~socket = event "dbus_started" [ ("pid", `Int pid); ("socket", `String socket) ]
let chrome_started ~pid ~profile ~display = event "chrome_started" [ ("pid", `Int pid); ("user_data_dir", `String profile); ("display", `String display) ]
let cua_started ~pid ~socket = event "cua_started" [ ("pid", `Int pid); ("socket", `String socket) ]
let exec ~cmd ~sandbox ~network_mode = event "exec" [ ("cmd", `List (List.map (fun s -> `String s) cmd)); ("sandbox", `Bool sandbox); ("network_mode", match network_mode with Some m -> `String m | None -> `Null) ]
let demo_complete ~ok ~evidence_dir = event "demo_complete" [ ("ok", `Bool ok); ("evidence_dir", `String evidence_dir) ]
let session_replaced ~session ~archived_audit = event "session_replaced" [ ("session", `String session); ("archived_audit", match archived_audit with Some a -> `String a | None -> `Null) ]
let session_destroyed ~session ~archived_audit = event "session_destroyed" [ ("session", `String session); ("archived_audit", match archived_audit with Some a -> `String a | None -> `Null) ]
let event_name j = Json_util.string_default "event" j ""
