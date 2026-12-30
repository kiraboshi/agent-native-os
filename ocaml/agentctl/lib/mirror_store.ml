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
  let path = Filename.concat spool (string_of_int seq ^ ".json") in
  let tmp = path ^ ".tmp" in
  let text = Json_util.sorted_json (sealed_spool_record ~cid ~cell_rec) ^ "\n" in
  let oc = open_out_gen [ Open_creat; Open_trunc; Open_wronly; Open_binary ] 0o644 tmp in
  output_string oc text;
  close_out oc;
  Unix.chmod tmp 0o644;
  Unix.rename tmp path

let last_mirror_seq path =
  match Audit.read_lines path |> List.filter (fun l -> String.trim l <> "") |> List.rev with
  | [] -> (0, "")
  | last :: _ -> (match Yojson.Safe.from_string last with `Assoc f -> (match List.assoc_opt "mirror_seq" f with Some (`Int i) -> (i, Json_util.string_default "mirror_hash" (`Assoc f) "") | _ -> (0, "")) | _ -> (0, ""))

let append_mirror_record ~runtime ~cid ~cell_rec =
  write_spool_record ~runtime ~cid ~cell_rec;
  let path = mirror_chain_path runtime cid in
  State_store.rec_mkdir (Filename.dirname path);
  let lock_path = path ^ ".lock" in
  let lock_fd = Unix.openfile lock_path [ Unix.O_WRONLY; Unix.O_CREAT ] 0o600 in
  Unix.lockf lock_fd Unix.F_LOCK 0;
  let mseq, prev = last_mirror_seq path in
  let rec_ =
    `Assoc
      [
        ("mirror_seq", `Int (mseq + 1));
        ("cell_id", `String cid);
        ("cell_seq", `Int (Json_util.int_default "seq" cell_rec 0));
        ("cell_hash", match Json_util.member "hash" cell_rec with Some v -> v | None -> `Null);
        ("prev_mirror_hash", `String prev);
        ("ts", `String (Json_util.now_iso ()));
      ]
  in
  let hash = Digestif.SHA256.(to_hex (digest_string (Json_util.canonical_json rec_))) in
  let rec_ = match rec_ with `Assoc f -> `Assoc (f @ [ ("mirror_hash", `String hash) ]) | _ -> rec_ in
  let fd = Unix.openfile path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_APPEND ] 0o600 in
  let payload = Bytes.of_string (Yojson.Safe.to_string rec_ ^ "\n") in
  ignore (Unix.write fd payload 0 (Bytes.length payload));
  Unix.fsync fd;
  Unix.close fd;
  Unix.chmod path 0o600;
  Unix.close lock_fd;
  rec_

let bridge_request_valid ~cell_exists ~cell_id = cell_id <> "" && cell_exists

let bridge_seq_seen ~last_seq ~seq = seq > last_seq

let bridge_heartbeat_update ~last_hb ~now ~cid = (cid, now) :: List.remove_assoc cid last_hb

let bridge_gap_due ~last_hb ~flagged ~now ~gap_timeout =
  List.filter_map
    (fun (cid, t) -> if not (List.mem cid flagged) && now -. t > gap_timeout then Some cid else None)
    last_hb
