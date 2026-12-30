let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg
let with_root f = let d = Filename.temp_file "agentctl-appr-store-" "" in Sys.remove d; Unix.mkdir d 0o700; let cleanup () = ignore (Sys.command (Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x = f d in cleanup (); x with e -> cleanup (); raise e

let test_store () =
  with_root (fun runtime ->
      let r = match Approval.make ~id:"ap-1" ~nonce:"n" ~action:"a" ~detail:"d" ~agent:"agent" ~session:None ~created_at:"now" ~expires_at:10.0 ~expires_at_iso:"iso" with Ok r -> r | Error e -> fail "%s" e in
      Approval_store.write_state runtime r;
      check (Sys.file_exists (Approval_store.state_path runtime "ap-1")) "file";
      check (match Approval_store.read_state runtime "ap-1" with Ok x -> x.id = "ap-1" && x.nonce = None | _ -> false) "read";
      check (String.length (Approval_store.socket_path runtime) < 108) "sock";
      check (List.length (Approval_store.list_files runtime) = 1) "list")

let () = test_store (); print_endline "ok - approval store"
