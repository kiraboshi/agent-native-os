let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg
let with_root f = let d = Filename.temp_file "agentctl-appr-cmd-" "" in Sys.remove d; Unix.mkdir d 0o700; let cleanup () = ignore (Sys.command (Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x = f d in cleanup (); x with e -> cleanup (); raise e

let test_commands () =
  with_root (fun runtime ->
      let r = match Approval.make ~id:"ap-1" ~nonce:"n" ~action:"a" ~detail:"d" ~agent:"agent" ~session:None ~created_at:"now" ~expires_at:10.0 ~expires_at_iso:"iso" with Ok r -> r | Error e -> fail "%s" e in
      Approval_store.write_state runtime r;
      check (Approval_commands.expire_stale ~runtime ~now:20.0 = 1) "expire";
      check (match Approval_commands.list_pending ~runtime ~now:20.0 with `Assoc f -> List.assoc_opt "pending" f = Some (`List []) | _ -> false) "empty";
      check (match Approval_commands.state_view ~runtime ~id:"ap-1" with Ok _ -> true | _ -> false) "view")

let () = test_commands (); print_endline "ok - approval commands"
