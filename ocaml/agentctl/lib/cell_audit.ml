(** Pure verification for cell audit, mirror, and bridge records. *)

let cell_verify_chain (path : string) : Yojson.Safe.t =
  if not (Sys.file_exists path) then
    `Assoc
      [
        ("path", `String path);
        ("ok", `Bool false);
        ("records", `Int 0);
        ("first_bad_seq", `Null);
        ("reason", `String "chain does not exist");
        ("last_hash", `Null);
      ]
  else
    let lines = Audit.read_lines path in
    let records = ref 0 in
    let prev = ref "" in
    let expected = ref 1 in
    let first_bad = ref None in
    let reason = ref None in
    let last_hash = ref None in
    let ok = ref true in
    List.iteri
      (fun index line ->
        if !ok then
          let t = String.trim line in
          if t <> "" then (
            incr records;
            let lineno = index + 1 in
            match Yojson.Safe.from_string t with
            | exception Yojson.Json_error e ->
                ok := false;
                first_bad := Some lineno;
                reason := Some (Printf.sprintf "line %d: invalid JSON: %s" lineno e)
            | (`Assoc f as rec_) ->
                let given_prev = Json_util.string_default "prev_hash" rec_ "" in
                let seq = Json_util.int_default "seq" rec_ 0 in
                if given_prev <> !prev then (
                  ok := false;
                  first_bad := Some (if seq = 0 then lineno else seq);
                  reason := Some (Printf.sprintf "seq %d: prev_hash mismatch (want %s…)" seq (String.sub !prev 0 (min 12 (String.length !prev)))))
                else if seq <> !expected then (
                  ok := false;
                  first_bad := Some (if seq = 0 then lineno else seq);
                  reason := Some (Printf.sprintf "seq gap: got %d, want %d" seq !expected))
                else
                  let given = match List.assoc_opt "hash" f with Some (`String s) -> s | _ -> "" in
                  let body = `Assoc (List.filter (fun (k, _) -> k <> "hash") f) in
                  let want = Digestif.SHA256.(to_hex (digest_string (Json_util.canonical_json body))) in
                  if given <> want then (
                    ok := false;
                    first_bad := Some seq;
                    reason := Some (Printf.sprintf "seq %d: hash mismatch" seq))
                  else (prev := given; last_hash := Some given; incr expected)
            | _ ->
                ok := false;
                first_bad := Some lineno;
                reason := Some (Printf.sprintf "line %d: not an object" lineno)))
      lines;
    `Assoc
      [
        ("path", `String path);
        ("ok", `Bool !ok);
        ("records", `Int !records);
        ("first_bad_seq", match !first_bad with Some i -> `Int i | None -> `Null);
        ("reason", match !reason with Some s -> `String s | None -> `Null);
        ("last_hash", match !last_hash with Some s -> `String s | None -> `Null);
      ]

let mirror_verify (path : string) : Yojson.Safe.t =
  if not (Sys.file_exists path) then
    `Assoc
      [
        ("path", `String path);
        ("ok", `Bool true);
        ("records", `Int 0);
        ("last_hash", `Null);
        ("reason", `Null);
      ]
  else
    let lines = Audit.read_lines path in
    let records = ref 0 in
    let ok = ref true in
    let reason = ref None in
    let prev = ref "" in
    let last_hash = ref None in
    List.iteri
      (fun index line ->
        if !ok then
          let t = String.trim line in
          if t <> "" then (
            incr records;
            let lineno = index + 1 in
            match Yojson.Safe.from_string t with
            | exception Yojson.Json_error e ->
                ok := false;
                reason := Some (Printf.sprintf "line %d: invalid JSON: %s" lineno e)
            | (`Assoc f as rec_) ->
                let p = Json_util.string_default "prev_mirror_hash" rec_ "" in
                let given = match List.assoc_opt "mirror_hash" f with Some (`String s) -> s | _ -> "" in
                let body = `Assoc (List.filter (fun (k, _) -> k <> "mirror_hash") f) in
                let want = Digestif.SHA256.(to_hex (digest_string (Json_util.canonical_json body))) in
                if p <> !prev then (ok := false; reason := Some (Printf.sprintf "line %d: prev_mirror_hash mismatch" lineno))
                else if given <> want then (ok := false; reason := Some (Printf.sprintf "line %d: mirror_hash mismatch" lineno))
                else (prev := given; last_hash := Some given)
            | _ ->
                ok := false;
                reason := Some (Printf.sprintf "line %d: not an object" lineno)))
      lines;
    `Assoc
      [
        ("path", `String path);
        ("ok", `Bool !ok);
        ("records", `Int !records);
        ("last_hash", match !last_hash with Some s -> `String s | None -> `Null);
        ("reason", match !reason with Some s -> `String s | None -> `Null);
      ]

let audit_view ~(cell_id : string) ~(chains : (string * Yojson.Safe.t) list) : Yojson.Safe.t =
  let ok = List.for_all (fun (_, j) -> Json_util.bool_default "ok" j false) chains in
  let head = List.assoc_opt "audit/cell.jsonl" chains in
  let head_hash = match head with Some j -> Json_util.string_opt "last_hash" j | None -> None in
  let out =
    [
      ("cell", `String cell_id);
      ("ok", `Bool ok);
      ("chains", `Assoc chains);
      ("head_hash", match head_hash with Some s -> `String s | None -> `Null);
    ]
  in
  if ok then `Assoc out else `Assoc (out @ [ ("quarantined", `Bool true) ])

let mirror_view ~(cell_id : string) ~(integrity : string) ~(spool_records : int) ~(lag : int) ~(quarantined : bool) ~(spool_dir : string) ~(parent_mirror : Yojson.Safe.t) : Yojson.Safe.t =
  let out =
    [
      ("cell", `String cell_id);
      ("integrity", `String integrity);
      ("spool_records", `Int spool_records);
      ("lag", `Int lag);
      ("quarantined", `Bool quarantined);
      ("spool_dir", `String spool_dir);
      ("parent_mirror",
        `Assoc
          [
            ("ok", `Bool (Json_util.bool_default "ok" parent_mirror false));
            ("records", `Int (Json_util.int_default "records" parent_mirror 0));
            ("last_hash", match Json_util.string_opt "last_hash" parent_mirror with Some s -> `String s | None -> `Null);
            ("reason", match Json_util.string_opt "reason" parent_mirror with Some s -> `String s | None -> `Null);
          ]);
    ]
  in
  if Json_util.bool_default "ok" parent_mirror false then `Assoc out else `Assoc (out @ [ ("audit_broken", `Bool true) ])

let bridge_body env : Yojson.Safe.t =
  `Assoc
    (List.map
       (fun k ->
         (k, match Json_util.member k env with Some v -> v | None -> `Null))
       [ "cell_id"; "seq"; "hash"; "kind"; "payload"; "ts" ])

let bridge_verify ~(key : string) (env : Yojson.Safe.t) : bool =
  let blob = Json_util.canonical_json (bridge_body env) in
  let want = Digestif.SHA256.(to_hex (hmac_string ~key blob)) in
  let given = Json_util.string_default "sig" env "" in
  String.equal want given
