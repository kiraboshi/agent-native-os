(** Audit-chain append and cell-record persistence helpers. *)

let read_lines path =
  try
    let ic = open_in path in
    let rec loop acc = match input_line ic with line -> loop (line :: acc) | exception End_of_file -> close_in ic; List.rev acc in
    loop []
  with Sys_error _ -> []

let now_iso () =
  let tm = Unix.gmtime (Unix.time ()) in
  Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02d+00:00"
    (tm.tm_year + 1900) (tm.tm_mon + 1) tm.tm_mday
    tm.tm_hour tm.tm_min tm.tm_sec

let canonical_without_hash rec_ =
  match rec_ with
  | `Assoc f -> `Assoc (List.filter (fun (k, _) -> k <> "hash") f)
  | _ -> rec_

let append path (record : Yojson.Safe.t) =
  State_store.rec_mkdir (Filename.dirname path);
  let last = List.rev (read_lines path |> List.filter (fun l -> String.trim l <> "")) |> function h :: _ -> Some h | [] -> None in
  let seq, prev =
    match last with
    | Some line -> (match Yojson.Safe.from_string line with `Assoc f -> (match List.assoc_opt "seq" f with Some (`Int i) -> (i + 1, Json_util.string_default "hash" (`Assoc f) "") | _ -> (1, "")) | _ -> (1, ""))
    | None -> (1, "")
  in
  let fields = match record with `Assoc f -> List.filter (fun (k, _) -> k <> "seq" && k <> "prev_hash" && k <> "hash") f | _ -> [] in
  let rec_ = `Assoc (fields @ [ ("seq", `Int seq); ("prev_hash", `String prev) ]) in
  let hash = Digestif.SHA256.(to_hex (digest_string (Json_util.canonical_json rec_))) in
  let rec_ = match rec_ with `Assoc f -> `Assoc (f @ [ ("hash", `String hash) ]) | _ -> rec_ in
  let oc = open_out_gen [ Open_creat; Open_append; Open_text ] 0o600 path in
  output_string oc (Yojson.Safe.to_string rec_ ^ "\n");
  close_out oc;
  Unix.chmod path 0o600;
  rec_

let append_cell root cell_id ~action ~detail =
  let rec_ =
    `Assoc
      [
        ("cell_id", `String cell_id);
        ("ts", `String (now_iso ()));
        ("actor", `String "cell-controller");
        ("action", `String action);
        ("detail", detail);
      ]
  in
  let appended = append (State_store.cell_audit_path root cell_id) rec_ in
  let runtime = Filename.concat root "runtime" in
  ignore (Mirror_store.append_mirror_record ~runtime ~cid:cell_id ~cell_rec:appended);
  appended
