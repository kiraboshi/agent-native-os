let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let with_root f =
  let d = Filename.temp_file "agentctl-audit-archive-" "" in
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

let write path text =
  State_store.rec_mkdir (Filename.dirname path);
  let oc = open_out_bin path in
  output_string oc text;
  close_out oc

let test_archive () =
  with_root (fun root ->
      let cdir = Filename.concat (Filename.concat root "cells") "c-1" in
      let archive = Filename.concat (Filename.concat root "runtime") "audit/archive" in
      write (Filename.concat (Filename.concat cdir "audit") "cell.jsonl") "a\n";
      write (Filename.concat (Filename.concat (Filename.concat cdir "audit") "dsh") "root.jsonl") "b\n";
      write (Filename.concat (Filename.concat cdir "audit") "note.txt") "ignored\n";
      write (Filename.concat (Filename.concat (Filename.concat cdir "audit") "comms") "comms.jsonl") "c\n";
      let names = Cell_audit_contract.archive_audit_chains ~cell_dir:cdir ~archive_dir:archive ~cell_id:"c-1" in
      check (List.length names = 3) "count";
      List.iter
        (fun name ->
          check (Sys.file_exists (Filename.concat archive ("cell-c-1-" ^ name))) ("missing " ^ name))
        [ "cell.jsonl"; "root.jsonl"; "comms.jsonl" ];
      check (not (Sys.file_exists (Filename.concat archive "cell-c-1-note.txt"))) "ignore txt")

let () = test_archive (); print_endline "ok - cell audit archive"
