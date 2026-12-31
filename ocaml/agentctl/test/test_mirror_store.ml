let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg
let with_root f = let d = Filename.temp_file "agentctl-mirror-" "" in Sys.remove d; Unix.mkdir d 0o700; let cleanup () = ignore (Sys.command (Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x = f d in cleanup (); x with e -> cleanup (); raise e

let test_mirror () =
  with_root (fun root ->
      let runtime = Filename.concat root "runtime" in
      let cid = "c-1" in
      let rec_ = `Assoc [ ("seq", `Int 1); ("hash", `String "h"); ("action", `String "cell.create"); ("detail", `Assoc []) ] in
      let m = Mirror_store.append_mirror_record ~root ~runtime ~cid ~cell_rec:rec_ in
      check (Json_util.int_default "mirror_seq" m 0 = 1) "mseq";
      check (match Json_util.member "ts" m with Some (`String s) -> s <> "1970-01-01T00:00:00Z" | _ -> false) "timestamp";
      check (Sys.file_exists (Mirror_store.mirror_chain_path runtime cid)) "chain";
      check (Sys.file_exists (Mirror_store.mirror_chain_path runtime cid ^ ".lock")) "lock";
      let spool = Filename.concat (Filename.concat (Filename.concat (Filename.concat root "cells") cid) "mirror/spool") "1.json" in
      let text = match State_store.read_file spool with Some s -> s | None -> "" in
      check (String.length text > 0 && text.[0] = '{') "compact spool";
      check (Mirror_store.bridge_seq_seen ~last_seq:0 ~seq:1) "seq";
      check (not (Mirror_store.bridge_seq_seen ~last_seq:1 ~seq:1)) "dup";
      check (Mirror_store.bridge_gap_due ~last_hb:[ ("c-1", 1.0) ] ~flagged:[] ~now:10.0 ~gap_timeout:2.0 = [ "c-1" ]) "gap")

let () = test_mirror (); print_endline "ok - mirror store"
