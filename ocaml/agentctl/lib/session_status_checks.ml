(** Pure session status check contracts. *)

let network_isolated ~network_mode ~netns_pid ~ns_exists = network_mode = "isolated" && (match netns_pid with Some _ -> ns_exists | None -> false)
let atspi_bus ~dbus_stdout = String.contains (String.lowercase_ascii dbus_stdout) 't' && (try ignore (Str.search_forward (Str.regexp_string "boolean true") (String.lowercase_ascii dbus_stdout) 0); true with Not_found -> false)
let foreground_input ~xprop_stdout = try ignore (Str.search_forward (Str.regexp_string "ACTIVE_WINDOW") xprop_stdout 0); true with Not_found -> false
let network_interfaces ~nsenter_stdout =
  String.split_on_char '\n' nsenter_stdout |> List.filter_map (fun line -> if String.contains line ':' then match String.split_on_char ':' line with _ :: rest :: _ -> (match String.split_on_char '@' (String.trim rest) with name :: _ -> Some name | [] -> None) | _ -> None else None)
let cgroup_members ~procs_text = String.split_on_char ' ' (String.trim procs_text) |> List.filter (fun s -> s <> "") |> List.length
let service_child_uids_ok ~expected_uid ~pids = List.for_all (fun (name, uid) -> name = "netns" || uid = expected_uid) pids
let cdp_version_browser ~json = Json_util.string_default "Browser" json ""
