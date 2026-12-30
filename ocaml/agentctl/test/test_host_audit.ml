let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg
let with_root f = let d = Filename.temp_file "agentctl-host-audit-" "" in Sys.remove d; Unix.mkdir d 0o700; let cleanup () = ignore (Sys.command (Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x = f d in cleanup (); x with e -> cleanup (); raise e

let test_audit () =
  with_root (fun runtime ->
      check (String.length (Host_audit.audit_path runtime) > 0) "path";
      let m = Host_audit.missing_result "/x" in
      check (not (Json_util.bool_default "ok" m true)) "missing";
      let src = Filename.concat runtime "a.jsonl" in
      let oc = open_out src in output_string oc "x"; close_out oc;
      let dst = Host_audit.archive_path ~runtime ~sid:"s" ~timestamp_ms:123 in
      check (Host_audit.archive_if_present ~path:src ~dest:dst = Some dst && Sys.file_exists dst) "archive";
      let v = Host_audit.verify_result ~path:"/x" ~ok:true ~records:1 ~legacy_records:0 ~chained_records:1 ~first_bad_seq:None ~reason:None ~last_hash:(Some "h") in
      check (Json_util.bool_default "ok" v false) "verify")

let () = test_audit (); print_endline "ok - host audit"
