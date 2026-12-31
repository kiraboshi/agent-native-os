(** Hash-chained JSONL audit records compatible with agentctl's Audit. *)

let genesis_hash = String.make 64 '0'

let canonical_json (j : Yojson.Safe.t) : string =
  Json_util.canonical_json j

let content_hash (j : Yojson.Safe.t) : string =
  let fields =
    match j with
    | `Assoc fields -> List.filter (fun (k, _) -> k <> "hash") fields
    | _ -> []
  in
  Digestif.SHA256.(to_hex (digest_string (canonical_json (`Assoc fields))))

let is_chained (j : Yojson.Safe.t) =
  match j with
  | `Assoc fields -> List.mem_assoc "seq" fields && List.mem_assoc "prev_hash" fields && List.mem_assoc "hash" fields
  | _ -> false

let read_lines path =
  try
    let ic = open_in path in
    let rec loop acc =
      match input_line ic with
      | line -> loop (line :: acc)
      | exception End_of_file -> close_in ic; List.rev acc
    in
    loop []
  with Sys_error _ -> []

let verify_chain (path : string) : Yojson.Safe.t =
  let lines = read_lines path |> List.filter (fun l -> String.trim l <> "") in
  let records = ref 0 in
  let legacy = ref 0 in
  let chained = ref 0 in
  let prev = ref genesis_hash in
  let chain_started = ref false in
  let first_bad = ref None in
  let reason = ref None in
  let last_hash = ref None in
  List.iteri
    (fun i line ->
      if !reason = None then (
        incr records;
        match Yojson.Safe.from_string line with
        | exception Yojson.Json_error e ->
            first_bad := Some i;
            reason := Some (Printf.sprintf "line %d: invalid JSON: %s" i e)
        | (`Assoc _ as rec_) ->
            if is_chained rec_ then (
              chain_started := true;
              let h = match List.assoc_opt "hash" (match rec_ with `Assoc f -> f | _ -> []) with Some (`String s) -> s | _ -> "" in
              let p = match List.assoc_opt "prev_hash" (match rec_ with `Assoc f -> f | _ -> []) with Some (`String s) -> s | _ -> "" in
              if p <> !prev then (
                first_bad := Some i;
                reason := Some (Printf.sprintf "line %d: prev_hash does not match previous record" i))
              else if h <> content_hash rec_ then (
                first_bad := Some i;
                reason := Some (Printf.sprintf "line %d: hash does not match record content" i))
              else (
                incr chained;
                prev := h;
                last_hash := Some h))
            else (
              if !chain_started then (
                first_bad := Some i;
                reason := Some (Printf.sprintf "line %d: unchained record after chain start" i))
              else (
                incr legacy;
                prev := content_hash rec_))
        | _ ->
            first_bad := Some i;
            reason := Some (Printf.sprintf "line %d: record is not a JSON object" i)))
    lines;
  let ok = !reason = None && !chain_started in
  let exists = Sys.file_exists path in
  let reason = if !reason <> None then !reason else if not !chain_started then Some (if exists then "no hash-chained records" else "audit log does not exist") else None in
  `Assoc
    [
      ("path", `String path);
      ("ok", `Bool ok);
      ("records", `Int !records);
      ("legacy_records", `Int !legacy);
      ("chained_records", `Int !chained);
      ("first_bad_seq", match !first_bad with Some i -> `Int i | None -> `Null);
      ("reason", match reason with Some s -> `String s | None -> `Null);
      ("last_hash", match !last_hash with Some s -> `String s | None -> `Null);
    ]

let append_chain (path : string) (record : Yojson.Safe.t) : (Yojson.Safe.t, string) result =
  try
    let lines = read_lines path |> List.filter (fun l -> String.trim l <> "") in
    let seq, prev =
      match List.rev lines with
      | [] -> (1, genesis_hash)
      | last :: _ -> (
          match Yojson.Safe.from_string last with
          | `Assoc f ->
              let s = match List.assoc_opt "seq" f with Some (`Int i) -> i | _ -> 0 in
              let h = match List.assoc_opt "hash" f with Some (`String s) -> s | _ -> "" in
              (s + 1, h)
          | _ -> (1, genesis_hash)
          | exception _ -> (1, genesis_hash))
    in
    let fields =
      match record with
      | `Assoc f -> List.filter (fun (k, _) -> k <> "seq" && k <> "prev_hash" && k <> "hash") f
      | _ -> []
    in
    let rec_ = `Assoc (fields @ [ ("seq", `Int seq); ("prev_hash", `String prev) ]) in
    let hash = content_hash rec_ in
    let rec_ = `Assoc ((match rec_ with `Assoc f -> f | _ -> []) @ [ ("hash", `String hash) ]) in
    let oc = open_out_gen [ Open_creat; Open_append; Open_text ] 0o600 path in
    output_string oc (Yojson.Safe.to_string rec_ ^ "\n");
    close_out oc;
    Ok rec_
  with Sys_error e -> Error e
