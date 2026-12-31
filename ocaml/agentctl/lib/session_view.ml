(** Pure session status view composition. *)

let paths ~dir ~home ~xauthority ~chrome_profile ~cua_socket ~cua_browser_socket ~audit ~manifest ~desktop_manifest =
  `Assoc
    [
      ("dir", `String dir);
      ("home", `String home);
      ("xauthority", `String xauthority);
      ("chrome_profile", `String chrome_profile);
      ("cua_socket", `String cua_socket);
      ("cua_browser_socket", `String cua_browser_socket);
      ("audit", `String audit);
      ("manifest", `String manifest);
      ("desktop_manifest", `String desktop_manifest);
    ]

let pids_view pids =
  `Assoc (List.map (fun (name, pid) -> (name, `Assoc [ ("pid", `Int pid); ("alive", `Bool (Exec.pid_alive pid)) ])) pids)

let base_view ~id ~status ~host_id ~host_root ~service_account ~display ~cdp_port ~http_port ~screen ~cua_mode ~network_mode ~sandbox_policy ~egress_policy ~fail_closed ~paths ~pids =
  `Assoc
    [
      ("id", `String id);
      ("status", `String status);
      ("host_id", match host_id with Some h -> `String h | None -> `Null);
      ("host_root", `String host_root);
      ("service_account", match service_account with Some a -> `String a | None -> `Null);
      ("display", `String display);
      ("cdp_port", `Int cdp_port);
      ("http_port", `Int http_port);
      ("screen", `String screen);
      ("paths", paths);
      ("cua_mode", `String cua_mode);
      ("network_mode", `String network_mode);
      ("sandbox_policy", match sandbox_policy with Some p -> p | None -> `Null);
      ("egress_policy", match egress_policy with Some p -> p | None -> `Null);
      ("fail_closed", `Bool fail_closed);
      ("pids", pids_view pids);
      ("checks", `Assoc []);
    ]

let network_isolated ~network_mode ~netns_pid = network_mode = "isolated" && (match netns_pid with Some pid -> Exec.pid_alive pid | None -> false)

let service_child_uids_ok ~expected_uid ~pids = List.for_all (fun (name, uid) -> name = "netns" || uid = expected_uid) pids
let foreground_input ~xprop_stdout = String.contains xprop_stdout 'A' && (try ignore (Str.search_forward (Str.regexp_string "ACTIVE_WINDOW") xprop_stdout 0); true with Not_found -> false)
