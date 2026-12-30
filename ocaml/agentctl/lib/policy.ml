(** Pure policy decisions and records shared by host and cell commands. *)

let host_network_policy ?(state : Yojson.Safe.t option) () =
  match state with
  | Some j ->
      let v = Json_util.string_default "network_policy" j "" in
      if v = "" then "isolated" else v
  | None -> "isolated"

let isolation_active ~(network_policy : string) ~(bwrap_available : bool) =
  network_policy <> "none" && bwrap_available

let isolation_record ~(tier : string) ~(active : bool) ~(cgroup_applied : bool) ~(seccomp_supported : bool) : Yojson.Safe.t =
  let masked = if active then [ "/home"; "/root" ] else [] in
  let hidepid = if active && tier = "service-account" then "2" else if active then "pidns" else "" in
  let fields =
    [
      ("mount_ns", `Bool active);
      ("pid_ns", `Bool active);
      ("net_ns", `Bool active);
      ("loopback_only", `Bool active);
      ("tmp_private", `Bool active);
      ("masked", `List (List.map (fun s -> `String s) masked));
      ("ro_root", `Bool active);
      ("setpriv", `Bool (tier = "service-account" && active));
      ("cgroup", `Bool cgroup_applied);
      ("seccomp", `Bool (active && seccomp_supported));
      ("hidepid", if hidepid = "" then `Null else `String hidepid);
    ]
  in
  let fields =
    if active then fields
    else fields @ [ ("caveat", `String "isolation unavailable (bwrap missing or network.policy=none); cell runs unconfined") ]
  in
  `Assoc fields

let parse_memory_bytes s =
  let s = String.trim s in
  let n = String.length s in
  if n = 0 then Int64.mul 8L (Int64.mul 1024L (Int64.mul 1024L 1024L))
  else
    let suffix = s.[n - 1] in
    let mult = match suffix with 'K' | 'k' -> Some 1024L | 'M' | 'm' -> Some (Int64.mul 1024L 1024L) | 'G' | 'g' -> Some (Int64.mul 1024L (Int64.mul 1024L 1024L)) | 'T' | 't' -> Some (Int64.mul 1024L (Int64.mul 1024L (Int64.mul 1024L 1024L))) | _ -> None in
    match mult with
    | Some m ->
        let digits = String.sub s 0 (n - 1) in
        (try Int64.mul (Int64.of_string digits) m with _ -> Int64.mul 8L (Int64.mul 1024L (Int64.mul 1024L 1024L)))
    | None -> (try Int64.of_string s with _ -> Int64.mul 8L (Int64.mul 1024L (Int64.mul 1024L 1024L)))

let session_budget_check ~(memory_max : string) ~(requested_sessions : int) ~(session_memory_bytes : int64) : Yojson.Safe.t =
  let cell_cap = parse_memory_bytes memory_max in
  let need = Int64.mul (Int64.of_int requested_sessions) session_memory_bytes in
  let ok = need <= cell_cap in
  `Assoc
    [
      ("ok", `Bool ok);
      ("reason", if ok then `Null else `String "budget_exceeded");
      ("requested_sessions", `Int requested_sessions);
      ("session_memory_bytes", `Int (Int64.to_int session_memory_bytes));
      ("cell_memory_max", `Int (Int64.to_int cell_cap));
      ("needed", `Int (Int64.to_int need));
    ]

let egress_decision ~(mode : string) ~(netns_pid : int option) : (string, string) result =
  if mode = "host" then Error "host network mode is unfiltered"
  else if netns_pid = None then Error "no session network namespace"
  else Ok mode


let tier2_missing ~(tier : string) ~(root : bool) ~(owns_tree : bool) ~(sudoers_rule : bool) =
  if tier <> "service-account" || root then []
  else
    (if owns_tree then [] else [ "tree_owner" ])
    @ (if sudoers_rule then [] else [ "sudoers_rule" ])
