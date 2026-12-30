let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_audit () =
  let missing = Cell_audit.cell_verify_chain "/tmp/agentctl-chain-does-not-exist.jsonl" in
  check (not (Json_util.bool_default "ok" missing true)) "missing chain invalid";
  check (Json_util.string_default "reason" missing "" = "chain does not exist") "missing reason";
  let d = Filename.temp_file "agentctl-chain-" ".jsonl" in
  Sys.remove d;
  let body = `Assoc [ ("seq", `Int 1); ("cell_id", `String "c-1"); ("prev_hash", `String "") ] in
  let hash = Digestif.SHA256.(to_hex (digest_string (Json_util.canonical_json body))) in
  let rec_ = `Assoc [ ("seq", `Int 1); ("cell_id", `String "c-1"); ("prev_hash", `String ""); ("hash", `String hash) ] in
  let oc = open_out d in output_string oc (Yojson.Safe.to_string rec_ ^ "\n"); close_out oc;
  let v = Cell_audit.cell_verify_chain d in
  check (Json_util.bool_default "ok" v false) "cell chain";
  let out = Cell_audit.audit_view ~cell_id:"c-1" ~chains:[ ("audit/cell.jsonl", v) ] in
  check (Json_util.bool_default "ok" out false) "audit view";
  let bad = Filename.temp_file "agentctl-chain-bad-" ".jsonl" in
  let oc = open_out bad in output_string oc "\nnot-json\n"; close_out oc;
  let bv = Cell_audit.cell_verify_chain bad in
  check (Json_util.int_default "records" bv 0 = 1) "bad records";
  check (match Json_util.member "first_bad_seq" bv with Some (`Int 2) -> true | _ -> false) "line number";
  Sys.remove bad;
  Sys.remove d

let test_mirror () =
  let missing = Cell_audit.mirror_verify "/tmp/agentctl-mirror-does-not-exist.jsonl" in
  check (Json_util.bool_default "ok" missing false) "missing mirror ok";
  check (Json_util.int_default "records" missing 1 = 0) "missing mirror records";
  let d = Filename.temp_file "agentctl-mirror-" ".jsonl" in
  Sys.remove d;
  let body = `Assoc [ ("mirror_seq", `Int 1); ("prev_mirror_hash", `String "") ] in
  let hash = Digestif.SHA256.(to_hex (digest_string (Json_util.canonical_json body))) in
  let rec_ = `Assoc [ ("mirror_seq", `Int 1); ("prev_mirror_hash", `String ""); ("mirror_hash", `String hash) ] in
  let oc = open_out d in output_string oc (Yojson.Safe.to_string rec_ ^ "\n"); close_out oc;
  let v = Cell_audit.mirror_verify d in
  check (Json_util.bool_default "ok" v false) "mirror";
  let out = Cell_audit.mirror_view ~cell_id:"c-1" ~integrity:"best-effort" ~spool_records:1 ~lag:0 ~quarantined:false ~spool_dir:"/tmp/spool" ~parent_mirror:v in
  check (not (Json_util.bool_default "audit_broken" out false)) "mirror view";
  Sys.remove d

let test_bridge () =
  let env = `Assoc [ ("cell_id", `String "c-1"); ("seq", `Int 1); ("hash", `String "h"); ("kind", `String "heartbeat"); ("payload", `Assoc []); ("ts", `String "now"); ("sig", `String "bad") ] in
  check (not (Cell_audit.bridge_verify ~key:"k" env)) "bad sig";
  let body = Cell_audit.bridge_body env in
  let sig_ = Digestif.SHA256.(to_hex (hmac_string ~key:"k" (Json_util.canonical_json body))) in
  let signed = match env with `Assoc f -> `Assoc (("sig", `String sig_) :: List.remove_assoc "sig" f) | _ -> env in
  check (Cell_audit.bridge_verify ~key:"k" signed) "good sig"

let () =
  List.iter (fun (name, f) -> try f (); print_endline ("ok - " ^ name) with e -> Printf.eprintf "FAIL - %s: %s\n" name (Printexc.to_string e); exit 1)
    [ ("cell audit", test_audit); ("mirror", test_mirror); ("bridge", test_bridge) ]
