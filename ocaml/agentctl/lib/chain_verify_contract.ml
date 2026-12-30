(** Pure mirror and cell chain verification contracts. *)

let sha256_json j = Digestif.SHA256.(to_hex (digest_string (Json_util.canonical_json j)))
let verify_mirror_lines ~path lines =
  let rec loop i records prev = function
    | [] -> `Assoc [ ("path", `String path); ("ok", `Bool true); ("records", `Int records); ("last_hash", if prev = "" then `Null else `String prev); ("reason", `Null) ]
    | line :: rest ->
      let t = String.trim line in
      if t = "" then loop (i + 1) records prev rest
      else
        match Yojson.Safe.from_string t with
        | exception _ -> `Assoc [ ("path", `String path); ("ok", `Bool false); ("records", `Int records); ("last_hash", `Null); ("reason", `String (Printf.sprintf "line %d: invalid JSON" i)) ]
        | `Assoc fields ->
          let prev_hash = match List.assoc_opt "prev_mirror_hash" fields with Some (`String s) -> s | _ -> "" in
          if prev_hash <> prev then `Assoc [ ("path", `String path); ("ok", `Bool false); ("records", `Int records); ("last_hash", `Null); ("reason", `String (Printf.sprintf "line %d: prev_mirror_hash mismatch" i)) ]
          else
            let given = match List.assoc_opt "mirror_hash" fields with Some (`String s) -> s | _ -> "" in
            let body = `Assoc (List.remove_assoc "mirror_hash" fields) in
            let want = sha256_json body in
            if given <> want then `Assoc [ ("path", `String path); ("ok", `Bool false); ("records", `Int records); ("last_hash", `Null); ("reason", `String (Printf.sprintf "line %d: mirror_hash mismatch" i)) ]
            else loop (i + 1) (records + 1) given rest
        | _ -> `Assoc [ ("path", `String path); ("ok", `Bool false); ("records", `Int records); ("last_hash", `Null); ("reason", `String (Printf.sprintf "line %d: not an object" i)) ]
  in
  loop 1 0 "" lines
let verify_chain_lines ~path lines =
  let rec loop i records expected prev = function
    | [] -> `Assoc [ ("path", `String path); ("ok", `Bool true); ("records", `Int records); ("first_bad_seq", `Null); ("reason", `Null); ("last_hash", if prev = "" then `Null else `String prev) ]
    | line :: rest ->
      let t = String.trim line in
      if t = "" then loop (i + 1) records expected prev rest
      else
        match Yojson.Safe.from_string t with
        | exception _ -> `Assoc [ ("path", `String path); ("ok", `Bool false); ("records", `Int records); ("first_bad_seq", `Int i); ("reason", `String (Printf.sprintf "line %d: invalid JSON" i)); ("last_hash", `Null) ]
        | `Assoc fields ->
          let seq = match List.assoc_opt "seq" fields with Some (`Int n) -> n | _ -> i in
          let prev_hash = match List.assoc_opt "prev_hash" fields with Some (`String s) -> s | _ -> "" in
          if prev_hash <> prev then `Assoc [ ("path", `String path); ("ok", `Bool false); ("records", `Int records); ("first_bad_seq", `Int seq); ("reason", `String (Printf.sprintf "seq %d: prev_hash mismatch" seq)); ("last_hash", `Null) ]
          else if seq <> expected then `Assoc [ ("path", `String path); ("ok", `Bool false); ("records", `Int records); ("first_bad_seq", `Int seq); ("reason", `String (Printf.sprintf "seq gap: got %d, want %d" seq expected)); ("last_hash", `Null) ]
          else
            let given = match List.assoc_opt "hash" fields with Some (`String s) -> s | _ -> "" in
            let body = `Assoc (List.remove_assoc "hash" fields) in
            let want = sha256_json body in
            if given <> want then `Assoc [ ("path", `String path); ("ok", `Bool false); ("records", `Int records); ("first_bad_seq", `Int seq); ("reason", `String (Printf.sprintf "seq %d: hash mismatch" seq)); ("last_hash", `Null) ]
            else loop (i + 1) (records + 1) (expected + 1) given rest
        | _ -> `Assoc [ ("path", `String path); ("ok", `Bool false); ("records", `Int records); ("first_bad_seq", `Int i); ("reason", `String (Printf.sprintf "line %d: not an object" i)); ("last_hash", `Null) ]
  in
  loop 1 0 1 "" lines
let mirror_missing path = `Assoc [ ("path", `String path); ("ok", `Bool true); ("records", `Int 0); ("last_hash", `Null); ("reason", `Null) ]
let chain_missing path = `Assoc [ ("path", `String path); ("ok", `Bool false); ("records", `Int 0); ("first_bad_seq", `Null); ("reason", `String "chain does not exist"); ("last_hash", `Null) ]
let mirror_verify_fields = [ "path"; "ok"; "records"; "last_hash"; "reason" ]
let chain_verify_fields = [ "path"; "ok"; "records"; "first_bad_seq"; "reason"; "last_hash" ]
let mirror_hash_field = "mirror_hash"
let mirror_prev_field = "prev_mirror_hash"
let chain_hash_field = "hash"
let chain_prev_field = "prev_hash"
let chain_seq_field = "seq"
let chain_first_bad_field = "first_bad_seq"
let chain_missing_reason = "chain does not exist"
let verify_records_key = "records"
let verify_ok_key = "ok"
let verify_reason_key = "reason"
let verify_last_hash_key = "last_hash"
let verify_path_key = "path"
let verify_mirror_default_records = 0
let verify_chain_default_records = 0
let verify_chain_default_expected_seq = 1
let verify_mirror_prefix = "mirror-"
let verify_mirror_suffix = ".jsonl"
let verify_chain_jsonl = true
let verify_chain_requires_prev = true
let verify_chain_requires_seq = true
let verify_chain_requires_hash = true
let verify_mirror_requires_prev = true
let verify_mirror_requires_hash = true
let verify_mirror_missing_ok = true
let verify_chain_missing_ok = false
let verify_reason_json = "invalid JSON"
let verify_reason_not_object = "not an object"
let verify_reason_prev_mismatch = "prev_hash mismatch"
let verify_reason_mirror_prev_mismatch = "prev_mirror_hash mismatch"
let verify_reason_mirror_hash_mismatch = "mirror_hash mismatch"
let verify_reason_hash_mismatch = "hash mismatch"
let verify_reason_seq_gap = "seq gap"
let verify_line_prefix = "line "
let verify_seq_prefix = "seq "
let verify_want_prefix = "want "
let verify_sha256 = true
let verify_sort_keys = true
let verify_compact_json = true
let verify_first_bad_none = `Null
let verify_last_hash_none = `Null
