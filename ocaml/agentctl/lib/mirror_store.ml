(** Durable mirror-chain and bridge state helpers. *)

let mirror_dir runtime = Filename.concat (Filename.concat runtime "cells") "mirror"
let mirror_chain_path runtime cid = Filename.concat (mirror_dir runtime) ("mirror-" ^ cid ^ ".jsonl")
let mirror_socket_path runtime = Filename.concat (Filename.concat runtime "cells") "mirror.sock"
let bridge_socket_path runtime = Filename.concat (Filename.concat runtime "cells") "bridge.sock"

let payload_digest detail = Digestif.SHA256.(to_hex (digest_string (Json_util.canonical_json detail)))

let sealed_spool_record ~cid ~cell_rec =
  let seq = Json_util.int_default "seq" cell_rec 0 in
  `Assoc
    [
      ("cell_id", `String cid);
      ("cell_seq", `Int seq);
      ("cell_hash", match Json_util.member "hash" cell_rec with Some v -> v | None -> `Null);
      ("kind", match Json_util.member "action" cell_rec with Some v -> v | None -> `Null);
      ("payload_digest", `String (payload_digest (match Json_util.member "detail" cell_rec with Some v -> v | None -> `Assoc [])));
    ]

let write_spool_record ~runtime ~cid ~cell_rec =
  let seq = Json_util.int_default "seq" cell_rec 0 in
  let spool = Filename.concat (Filename.concat (Filename.concat runtime "cells") cid) "mirror/spool" in
  State_store.rec_mkdir spool;
  State_store.atomic_write ~mode:0o644 (Filename.concat spool (string_of_int seq ^ ".json")) (sealed_spool_record ~cid ~cell_rec)

let last_mirror_seq path =
  match Audit.read_lines path |> List.filter (fun l -> String.trim l <> "") |> List.rev with
  | [] -> (0, "")
  | last :: _ -> (match Yojson.Safe.from_string last with `Assoc f -> (match List.assoc_opt "mirror_seq" f with Some (`Int i) -> (i, Json_util.string_default "mirror_hash" (`Assoc f) "") | _ -> (0, "")) | _ -> (0, ""))

let append_mirror_record ~runtime ~cid ~cell_rec =
  write_spool_record ~runtime ~cid ~cell_rec;
  let path = mirror_chain_path runtime cid in
  State_store.rec_mkdir (Filename.dirname path);
  let mseq, prev = last_mirror_seq path in
  let rec_ =
    `Assoc
      [
        ("mirror_seq", `Int (mseq + 1));
        ("cell_id", `String cid);
        ("cell_seq", `Int (Json_util.int_default "seq" cell_rec 0));
        ("cell_hash", match Json_util.member "hash" cell_rec with Some v -> v | None -> `Null);
        ("prev_mirror_hash", `String prev);
        ("ts", `String "1970-01-01T00:00:00Z");
      ]
  in
  let hash = Digestif.SHA256.(to_hex (digest_string (Json_util.canonical_json rec_))) in
  let rec_ = match rec_ with `Assoc f -> `Assoc (f @ [ ("mirror_hash", `String hash) ]) | _ -> rec_ in
  let oc = open_out_gen [ Open_creat; Open_append; Open_text ] 0o600 path in
  output_string oc (Yojson.Safe.to_string rec_ ^ "\n");
  close_out oc;
  Unix.chmod path 0o600;
  rec_

let bridge_request_valid ~cell_exists ~cell_id = cell_id <> "" && cell_exists

let bridge_seq_seen ~last_seq ~seq = seq > last_seq

let bridge_heartbeat_update ~last_hb ~now ~cid = (cid, now) :: List.remove_assoc cid last_hb

let bridge_gap_due ~last_hb ~flagged ~now ~gap_timeout =
  List.filter_map
    (fun (cid, t) -> if not (List.mem cid flagged) && now -. t > gap_timeout then Some cid else None)
    last_hb
