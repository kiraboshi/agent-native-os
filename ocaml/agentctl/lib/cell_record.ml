(** Pure construction and updates of the durable cell.json record. *)

let now = "1970-01-01T00:00:00Z"

let port_json (p : Alloc.plan) : Yojson.Safe.t =
  `Assoc
    [
      ("xmpp_c2s", `Int p.xmpp_c2s);
      ("msgboard", `Int p.msgboard);
      ("cdp_base", `Int p.cdp_base);
      ("http_base", `Int p.http_base);
      ("dsh_web", `Int p.dsh_web);
      ("quota", `Int p.quota);
    ]


(** Python json.dumps(..., sort_keys=True) default separators: ", " and ": ". *)
let py_dumps (j : Yojson.Safe.t) : string =
  let rec go = function
    | `Assoc fields ->
        let fields = List.sort (fun (a, _) (b, _) -> String.compare a b) fields in
        "{" ^ String.concat ", " (List.map (fun (k, v) -> Yojson.Safe.to_string (`String k) ^ ": " ^ go v) fields) ^ "}"
    | `List l -> "[" ^ String.concat ", " (List.map go l) ^ "]"
    | `String s -> Yojson.Safe.to_string (`String s)
    | `Bool b -> if b then "true" else "false"
    | `Null -> "null"
    | `Int i -> string_of_int i
    | `Intlit s -> s
    | `Float f -> Printf.sprintf "%g" f
    | `Tuple _ | `Variant _ -> Yojson.Safe.to_string j
  in
  go j

let spec_digest spec_json = Digestif.SHA256.(to_hex (digest_string (py_dumps spec_json)))

let make ~cell_id ~root ~created_at ~euid ~egid (spec : Spec.spec) (plan : Alloc.plan) : Yojson.Safe.t =
  let domain = cell_id ^ ".cells.local" in
  let tier = spec.account_tier in
  let service_account = if tier = "service-account" then Some ("agentctl-cell-" ^ cell_id) else None in
  let uid = if tier = "service-account" then plan.uid else euid in
  let gid = if tier = "service-account" then plan.uid else egid in
  `Assoc
    [
      ("version", `Int 1);
      ("id", `String cell_id);
      ("tier", `String tier);
      ("uid", `Int uid);
      ("gid", `Int gid);
      ("service_account", match service_account with Some s -> `String s | None -> `Null);
      ("status", `String "created");
      ("root", `String root);
      ("created_at", `String created_at);
      ("index", `Int plan.index);
      ("display_base", `Int plan.display_base);
      ("port_base", `Int plan.port_base);
      ("ports", port_json plan);
      ("xmpp",
        `Assoc
          [
            ("domain", `String domain);
            ("c2s_port", `Int plan.xmpp_c2s);
            ("muc_domain", `String ("conference." ^ domain));
            ("mode", `String spec.xmpp_mode);
            ("shared_accounts_max", `Int spec.xmpp_shared_accounts_max);
            ("shared_bytes_max", `Int spec.xmpp_shared_bytes_max);
          ]);
      ("msgboard", `Assoc [ ("port", `Int plan.msgboard) ]);
      ("dsh",
        `Assoc
          [
            ("profile", `String spec.dsh_profile);
            ("web_port", `Int plan.dsh_web);
            ("root_agent_role", `String spec.dsh_root_agent_role);
            ("root_session_id", `Null);
          ]);
      ("network", `Assoc [ ("policy", `String spec.network_policy); ("egress", `List (List.map (fun x -> `String x) spec.network_egress)) ]);
      ("cgroup",
        `Assoc
          [
            ("path", `String (Printf.sprintf "agentctl-cells.slice/cell-%s.slice" cell_id));
            ("pids_max", `Int spec.resources_pids_max);
            ("memory_max", `String spec.resources_memory_max);
            ("cpu_max", `String spec.resources_cpu_max);
            ("applied", `Assoc []);
          ]);
      ("quota", `Assoc [ ("tokens_per_hour", `Int spec.dsh_tokens_per_hour); ("port", `Int plan.quota) ]);
      ("lifecycle",
        `Assoc
          [
            ("ttl", `String spec.lifecycle_ttl);
            ("lease", `String spec.lifecycle_lease);
            ("on_ttl_expiry", `String spec.lifecycle_on_ttl_expiry);
            ("snapshot_retention", `Int spec.lifecycle_snapshot_retention);
            ("expires_at", `Null);
            ("last_activity", `Null);
          ]);
      ("audit", `Assoc [ ("chain", `String "audit/cell.jsonl"); ("head_hash", `Null) ]);
      ("mirror", `Assoc [ ("integrity", `String (if tier = "same-uid" then "best-effort" else "enforced")) ]);
      ("isolation_caveat", `String (if tier = "same-uid" then "A3 residual" else ""));
      ("spec", Spec.to_json spec);
      ("spec_digest", `String (spec_digest (Spec.to_json spec)));
    ]

let assoc_update key value j =
  match j with
  | `Assoc f -> `Assoc ((key, value) :: List.remove_assoc key f)
  | _ -> `Assoc [ (key, value) ]

let apply_spec ~cell_id ~euid ~egid (cell : Yojson.Safe.t) (spec : Spec.spec) (plan : Alloc.plan) : Yojson.Safe.t =
  let tier = spec.account_tier in
  let cell =
    cell
    |> assoc_update "tier" (`String tier)
    |> assoc_update "uid" (`Int (if tier = "service-account" then plan.uid else euid))
    |> assoc_update "gid" (`Int (if tier = "service-account" then plan.uid else egid))
    |> assoc_update "service_account" (if tier = "service-account" then `String ("agentctl-cell-" ^ cell_id) else `Null)
  in
  let cell =
    cell
    |> assoc_update "cgroup"
         (`Assoc
            [
              ("path", `String (Printf.sprintf "agentctl-cells.slice/cell-%s.slice" cell_id));
              ("pids_max", `Int spec.resources_pids_max);
              ("memory_max", `String spec.resources_memory_max);
              ("cpu_max", `String spec.resources_cpu_max);
              ("applied", `Assoc []);
            ])
    |> assoc_update "network" (`Assoc [ ("policy", `String spec.network_policy); ("egress", `List (List.map (fun x -> `String x) spec.network_egress)) ])
    |> assoc_update "quota" (`Assoc [ ("tokens_per_hour", `Int spec.dsh_tokens_per_hour); ("port", `Int plan.quota) ])
    |> assoc_update "lifecycle"
         (`Assoc
            [
              ("ttl", `String spec.lifecycle_ttl);
              ("lease", `String spec.lifecycle_lease);
              ("on_ttl_expiry", `String spec.lifecycle_on_ttl_expiry);
              ("snapshot_retention", `Int spec.lifecycle_snapshot_retention);
              ("expires_at", `Null);
              ("last_activity", `Null);
            ])
    |> assoc_update "mirror" (`Assoc [ ("integrity", `String (if tier = "same-uid" then "best-effort" else "enforced")) ])
    |> assoc_update "isolation_caveat" (`String (if tier = "same-uid" then "A3 residual" else ""))
    |> assoc_update "spec" (Spec.to_json spec)
  in
  assoc_update "spec_digest" (`String (spec_digest (Spec.to_json spec))) cell

let snapshot_meta ~snapshot_id ~cell ~ts ~audit_ok ~audit_head ~subdirs : Yojson.Safe.t =
  `Assoc
    [
      ("snapshot_id", `String snapshot_id);
      ("cell", `String cell);
      ("ts", `String ts);
      ("audit_ok", `Bool audit_ok);
      ("audit_head", match audit_head with Some s -> `String s | None -> `Null);
      ("subdirs", `Int subdirs);
    ]
