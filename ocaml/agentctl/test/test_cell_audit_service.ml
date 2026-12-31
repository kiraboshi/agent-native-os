let check b msg = if not b then failwith msg

let with_root f =
  let d = Filename.temp_file "agentctl-audit-" "" in
  Sys.remove d;
  Unix.mkdir d 0o700;
  let cleanup () = ignore (Sys.command (Printf.sprintf "rm -rf %s" (Filename.quote d))) in
  try
    let x = f d in
    cleanup ();
    x
  with e ->
    cleanup ();
    raise e

let append_cell root cid action =
  ignore (Audit_store.append_cell root cid ~action ~detail:(`Assoc []))

let () =
  with_root (fun root ->
      match Cell_create.create ~root ~euid:1000 ~egid:1000 (Spec.parse Spec.default_toml) with
      | Error _ -> failwith "create"
      | Ok cell ->
          let cid = Json_util.string_default "id" cell "" in
          append_cell root cid "cell.create";
          let out, ok =
            match Cell_audit_service.verify ~root ~cell_id:cid with
            | Ok (out, ok) -> (out, ok)
            | Error _ -> failwith "verify"
          in
          check ok "valid chain verifies";
          check (Json_util.bool_default "ok" out false) "view ok";
          check (not (Json_util.bool_default "quarantined" out false)) "valid chain not quarantined";
          let head = Json_util.string_opt "head_hash" out in
          check (head <> None) "head hash present";
          let stored = match State_store.read_cell root cid with Ok j -> j | Error _ -> failwith "read cell" in
          let audit = Option.get (Json_util.member "audit" stored) in
          check (Json_util.string_opt "head_hash" audit = head) "head hash persisted";
          (* Tamper the chain: quarantine and audit.broken. *)
          let chain = State_store.cell_audit_path root cid in
          let text = Option.get (State_store.read_file chain) in
          let tampered = String.map (fun c -> if c = 'a' then 'b' else c) text in
          let oc = open_out chain in
          output_string oc tampered;
          close_out oc;
          let out2, ok2 =
            match Cell_audit_service.verify ~root ~cell_id:cid with
            | Ok (out, ok) -> (out, ok)
            | Error _ -> failwith "verify tampered"
          in
          check (not ok2) "tampered chain fails";
          check (Json_util.bool_default "quarantined" out2 false) "tampered chain quarantined";
          let stored2 = match State_store.read_cell root cid with Ok j -> j | Error _ -> failwith "read cell 2" in
          check (Json_util.string_default "status" stored2 "" = "QUARANTINED") "cell quarantined";
          let events = Audit.read_lines chain in
          let broken =
            List.exists
              (fun line ->
                match Yojson.Safe.from_string line with
                | `Assoc f -> Json_util.string_default "action" (`Assoc f) "" = "audit.broken"
                | _ -> false
                | exception _ -> false)
              events
          in
          check broken "audit.broken appended";
          print_endline "ok - cell audit service")
