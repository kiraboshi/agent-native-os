let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-audit-append-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  let runtime = Filename.concat root "runtime" in
  let path = Host_audit.audit_path runtime in
  let rec_ =
    `Assoc
      [ ("ts", `String (Json_util.now_iso ())); ("event", `String "broker_started");
        ("action", `String "broker_started"); ("actor", `String "controller"); ("pid", `Int 7) ]
  in
  let appended = Audit_store.append ~genesis:Audit.genesis_hash path rec_ in
  check (Json_util.int_default "seq" appended 0 = 1) "seq1";
  let appended2 = Audit_store.append ~genesis:Audit.genesis_hash path (`Assoc [ ("event", `String "broker_stopped") ]) in
  check (Json_util.int_default "seq" appended2 0 = 2) "seq2";
  let v = Audit.verify_chain path in
  check (Json_util.bool_default "ok" v false) "verify";
  check (Json_util.int_default "records" v 0 = 2) "records";
  print_endline "ok - audit append")
