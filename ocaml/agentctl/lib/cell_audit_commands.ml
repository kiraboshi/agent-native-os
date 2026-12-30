(** Pure cell audit verification and quarantine contracts. *)

let chains_result ~cell_id ~chains ~head_hash =
  let ok = List.for_all (fun (_, c) -> Json_util.bool_default "ok" c false) chains in
  let out =
    `Assoc
      [
        ("cell", `String cell_id);
        ("ok", `Bool ok);
        ("chains", `Assoc chains);
        ("head_hash", match head_hash with Some h -> `String h | None -> `Null);
      ]
  in
  (out, ok)

let quarantine_update ~(cell : Yojson.Safe.t) ~head_hash =
  let audit = match Json_util.member "audit" cell with Some (`Assoc f) -> f | _ -> [] in
  let audit = (match head_hash with Some h -> ("head_hash", `String h) :: List.remove_assoc "head_hash" audit | None -> audit) in
  let audit = ("verified", `Bool false) :: List.remove_assoc "verified" audit in
  `Assoc ((match cell with `Assoc f -> List.remove_assoc "audit" (List.remove_assoc "status" f) | _ -> []) @ [ ("status", `String "QUARANTINED"); ("audit", `Assoc audit) ])

let head_update ~(cell : Yojson.Safe.t) ~head_hash =
  match head_hash with
  | None -> cell
  | Some h ->
      let audit = match Json_util.member "audit" cell with Some (`Assoc f) -> f | _ -> [] in
      let audit = ("head_hash", `String h) :: List.remove_assoc "head_hash" audit in
      (match cell with
      | `Assoc f -> `Assoc (("audit", `Assoc audit) :: List.remove_assoc "audit" f)
      | _ -> cell)

let audit_broken_detail ~chains =
  `Assoc [ ("chains", `Assoc (List.filter_map (fun (k, c) -> if Json_util.bool_default "ok" c true then None else Some (k, match Json_util.member "reason" c with Some r -> r | None -> `Null)) chains)) ]

let quarantined_flag = `Assoc [ ("quarantined", `Bool true) ]
let audit_verify_exit ok = if ok then 0 else 1
let audit_sub_action = "verify"
