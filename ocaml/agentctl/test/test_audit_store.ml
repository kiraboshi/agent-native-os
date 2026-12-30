let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_append () =
  let root = Filename.temp_file "agentctl-audit-store-" "" in
  Sys.remove root; Unix.mkdir root 0o700;
  let cid = "c-00000001" in
  let path = State_store.cell_audit_path root cid in
  ignore (Audit_store.append_cell root cid ~action:"cell.create" ~detail:(`Assoc [ ("tier", `String "same-uid") ]));
  ignore (Audit_store.append_cell root cid ~action:"cell.evidence.collect" ~detail:(`Assoc []));
  let v = Cell_audit.cell_verify_chain path in
  if not (Json_util.bool_default "ok" v false) then fail "%s" (Yojson.Safe.to_string v);
  check (Json_util.int_default "records" v 0 = 2) "records";
  let first =
    match Audit_store.read_lines path with
    | line :: _ -> Yojson.Safe.from_string line
    | [] -> fail "no audit records"
  in
  check (match Json_util.member "ts" first with Some (`String s) -> s <> "" | _ -> false) "timestamp";
  check (Sys.file_exists (Mirror_store.mirror_chain_path (Filename.concat root "runtime") cid)) "mirror chain";
  let g = Cell_commands.gc_view ~now:"2026-01-01" ~cells:[ (cid, `Assoc [ ("status", `String "bootstrap_failed") ]) ] ~dry_run:true in
  check (match Json_util.member "reap" g with Some (`List [ _ ]) -> true | _ -> false) "gc";
  check (Cell_commands.destroy_confirmation ~cell_id:cid ~confirm:None ~yes:false <> Ok ()) "confirm";
  ignore (Sys.command (Printf.sprintf "rm -rf %s" (Filename.quote root)))

let () = test_append (); print_endline "ok - audit store"
