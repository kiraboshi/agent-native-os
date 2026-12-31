(** Cell spec parsing and validation (the TOML subset used by cell.toml). *)

type spec = {
  version : int;
  account_tier : string;
  resources_pids_max : int;
  resources_memory_max : string;
  resources_cpu_max : string;
  resources_max_depth : int;
  network_policy : string;
  network_egress : string list;
  xmpp_mode : string;
  xmpp_shared_accounts_max : int;
  xmpp_shared_bytes_max : int;
  dsh_profile : string;
  dsh_root_agent_role : string;
  dsh_tokens_per_hour : int;
  dsh_concurrent_sessions : int;
  dsh_fleet_size_max : int;
  comms_stack : string;
  lifecycle_ttl : string;
  lifecycle_lease : string;
  lifecycle_on_ttl_expiry : string;
  lifecycle_snapshot_retention : int;
}

let default_toml = {|
version = 1
[account]
tier = "same-uid"
[resources]
pids_max = 4096
memory_max = "8G"
cpu_max = "400000 100000"
max_depth = 1
[network]
policy = "loopback-only"
egress = []
[xmpp]
mode = "per-cell"
shared_accounts_max = 50
shared_bytes_max = 104857600
[comms]
stack = "prosody+msgboard"
[dsh]
profile = "cell"
root_agent_role = "cell-lead"
tokens_per_hour = 2000000
fleet_size_max = 8
concurrent_sessions = 4
[lifecycle]
ttl = "8h"
lease = "30m"
snapshot_retention = 3
on_ttl_expiry = "snapshot-destroy"
|}

let strip_comment s =
  let n = String.length s in
  let rec go i =
    if i >= n then s
    else if s.[i] = '#' && (i = 0 || s.[i - 1] = ' ' || s.[i - 1] = '\t') then String.sub s 0 i
    else go (i + 1)
  in
  String.trim (go 0)

let unquote s =
  let s = String.trim s in
  if String.length s >= 2 && ((s.[0] = '"' && s.[String.length s - 1] = '"') || (s.[0] = '\'' && s.[String.length s - 1] = '\''))
  then String.sub s 1 (String.length s - 2)
  else s

let parse_simple (text : string) : (string, string) Hashtbl.t =
  let out = Hashtbl.create 32 in
  let section = ref "" in
  List.iter
    (fun raw ->
      let line = strip_comment raw in
      if line <> "" then
        if line.[0] = '[' && line.[String.length line - 1] = ']' then
          section := String.trim (String.sub line 1 (String.length line - 2))
        else
          match String.index_opt line '=' with
          | None -> ()
          | Some i ->
              let k = String.trim (String.sub line 0 i) in
              let v = String.trim (String.sub line (i + 1) (String.length line - i - 1)) in
              let key = if !section = "" then k else !section ^ "." ^ k in
              Hashtbl.replace out key (unquote v))
    (String.split_on_char '\n' text);
  out

let get tbl k d = match Hashtbl.find_opt tbl k with Some v -> v | None -> d
let get_int tbl k d = match Hashtbl.find_opt tbl k with Some v -> (try int_of_string v with _ -> d) | None -> d

let parse text =
  let tbl = parse_simple text in
  let egress =
    match Hashtbl.find_opt tbl "network.egress" with
    | None -> []
    | Some v ->
        let v = String.trim v in
        if v = "" || v = "[]" then []
        else
          let v = if v.[0] = '[' && v.[String.length v - 1] = ']' then String.sub v 1 (String.length v - 2) else v in
          String.split_on_char ',' v |> List.map (fun x -> unquote (String.trim x)) |> List.filter (fun x -> x <> "")
  in
  {
    version = get_int tbl "version" 0;
    account_tier = get tbl "account.tier" "same-uid";
    resources_pids_max = get_int tbl "resources.pids_max" 4096;
    resources_memory_max = get tbl "resources.memory_max" "8G";
    resources_cpu_max = get tbl "resources.cpu_max" "400000 100000";
    resources_max_depth = get_int tbl "resources.max_depth" 1;
    network_policy = get tbl "network.policy" "loopback-only";
    network_egress = egress;
    xmpp_mode = get tbl "xmpp.mode" "per-cell";
    xmpp_shared_accounts_max = get_int tbl "xmpp.shared_accounts_max" 50;
    xmpp_shared_bytes_max = get_int tbl "xmpp.shared_bytes_max" 104857600;
    dsh_profile = get tbl "dsh.profile" "cell";
    dsh_root_agent_role = get tbl "dsh.root_agent_role" "cell-lead";
    dsh_tokens_per_hour = get_int tbl "dsh.tokens_per_hour" 2000000;
    dsh_concurrent_sessions = get_int tbl "dsh.concurrent_sessions" 4;
    dsh_fleet_size_max = get_int tbl "dsh.fleet_size_max" 8;
    comms_stack = get tbl "comms.stack" "prosody+msgboard";
    lifecycle_ttl = get tbl "lifecycle.ttl" "8h";
    lifecycle_lease = get tbl "lifecycle.lease" "30m";
    lifecycle_on_ttl_expiry = get tbl "lifecycle.on_ttl_expiry" "snapshot-destroy";
    lifecycle_snapshot_retention = get_int tbl "lifecycle.snapshot_retention" 3;
  }

let parse_duration s =
  let s = String.trim s in
  if String.length s < 2 then Error ("invalid duration: " ^ s)
  else
    let unit = s.[String.length s - 1] in
    let n_text = String.sub s 0 (String.length s - 1) in
    let digits = n_text <> "" && String.for_all (fun c -> c >= '0' && c <= '9') n_text in
    let n = if digits then int_of_string_opt n_text else None in
    match (n, unit) with
    | Some n, ('s' | 'm' | 'h' | 'd') ->
        let mult = match unit with 's' -> 1 | 'm' -> 60 | 'h' -> 3600 | 'd' -> 86400 | _ -> 1 in
        Ok (n * mult)
    | _ -> Error ("invalid duration: " ^ s)

let validate (s : spec) : string list =
  let errs = ref [] in
  let add e = errs := e :: !errs in
  if s.version <> 1 then add "spec_invalid: version must be 1";
  if not (List.mem s.account_tier [ "same-uid"; "service-account" ]) then add "account.tier must be same-uid|service-account";
  if not (List.mem s.network_policy [ "none"; "netns"; "loopback-only" ]) then add "network.policy must be none|netns|loopback-only";
  (match (parse_duration s.lifecycle_ttl, parse_duration s.lifecycle_lease) with
  | Ok ttl, Ok lease -> if ttl < lease then add "lifecycle.ttl must be >= lifecycle.lease"
  | Error e, _ | _, Error e -> add e);
  if not (List.mem s.lifecycle_on_ttl_expiry [ "destroy"; "snapshot-destroy"; "stop" ]) then
    add "lifecycle.on_ttl_expiry must be destroy|snapshot-destroy|stop";
  List.rev !errs

let to_json (s : spec) : Yojson.Safe.t =
  `Assoc
    [
      ("version", `Int s.version);
      ("account", `Assoc [ ("tier", `String s.account_tier) ]);
      ("resources", `Assoc [ ("pids_max", `Int s.resources_pids_max); ("memory_max", `String s.resources_memory_max); ("cpu_max", `String s.resources_cpu_max); ("max_depth", `Int s.resources_max_depth) ]);
      ("network", `Assoc [ ("policy", `String s.network_policy); ("egress", `List (List.map (fun x -> `String x) s.network_egress)) ]);
      ("xmpp", `Assoc [ ("mode", `String s.xmpp_mode); ("shared_accounts_max", `Int s.xmpp_shared_accounts_max); ("shared_bytes_max", `Int s.xmpp_shared_bytes_max) ]);
      ("comms", `Assoc [ ("stack", `String s.comms_stack) ]);
      ("dsh", `Assoc [ ("profile", `String s.dsh_profile); ("root_agent_role", `String s.dsh_root_agent_role); ("tokens_per_hour", `Int s.dsh_tokens_per_hour); ("fleet_size_max", `Int s.dsh_fleet_size_max); ("concurrent_sessions", `Int s.dsh_concurrent_sessions) ]);
      ("lifecycle", `Assoc [ ("ttl", `String s.lifecycle_ttl); ("lease", `String s.lifecycle_lease); ("snapshot_retention", `Int s.lifecycle_snapshot_retention); ("on_ttl_expiry", `String s.lifecycle_on_ttl_expiry) ]);
    ]
