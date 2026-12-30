(** Pure snapshot and clone state contracts. *)

let snapshot_id ~timestamp ~suffix = Printf.sprintf "s-%s-%s" timestamp suffix

let snapshot_allowed ~audit_ok ~mirror_throttled ~force =
  if (not audit_ok) && not force then Error ("audit_unverified", "audit chain unverified; pass --force to snapshot anyway")
  else if mirror_throttled && not force then Error ("mirror_lag", "mirror lag throttle: spool over limits (mirror.lag); pass --force to snapshot anyway")
  else Ok ()

let snapshot_meta ~snapshot_id ~cell_id ~ts ~audit_ok ~audit_head ~subdirs =
  `Assoc
    [
      ("snapshot_id", `String snapshot_id);
      ("cell", `String cell_id);
      ("ts", `String ts);
      ("audit_ok", `Bool audit_ok);
      ("audit_head", match audit_head with Some h -> `String h | None -> `Null);
      ("subdirs", `Int subdirs);
    ]

let snapshot_response ~cell_id ~snapshot_id ~path =
  `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("snapshot_id", `String snapshot_id); ("path", `String path) ]

let retention_keep ~snapshots ~keep = if keep <= 0 then [] else let n = List.length snapshots in List.filteri (fun i _ -> i >= n - keep) snapshots

let clone_allowed ~source_status = if source_status = "active" then Error ("bad_state", "clone requires a stopped source cell") else Ok ()

let clone_response ~cell_id ~cloned_from = `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("cloned_from", `String cloned_from) ]

let clone_audit_detail ~source ~source_audit_hash = `Assoc [ ("source", `String source); ("source_audit_hash", match source_audit_hash with Some h -> `String h | None -> `Null) ]
