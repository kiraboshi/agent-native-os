let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_approval () =
  let r = match Approval.make ~id:"ap-1" ~nonce:"n" ~action:"run" ~detail:"cmd" ~agent:"a" ~session:(Some "s") ~created_at:"now" ~expires_at:100.0 ~expires_at_iso:"later" with Ok r -> r | Error e -> fail "%s" e in
  check (Approval.nonce_sha256 "n" = Digestif.SHA256.(to_hex (digest_string "n"))) "hash";
  check (match Approval.resolve r ~nonce:"n" ~decision:"approved" ~answerer:"uid:1" ~now:50.0 ~now_iso:"now" with Ok x -> x.status = Approval.Approved | _ -> false) "resolve";
  check (match Approval.resolve r ~nonce:"bad" ~decision:"approved" ~answerer:"uid:1" ~now:50.0 ~now_iso:"now" with Error _ -> true | _ -> false) "bad nonce";
  check (match Approval.resolve r ~nonce:"n" ~decision:"approved" ~answerer:"uid:1" ~now:200.0 ~now_iso:"now" with Error _ -> true | _ -> false) "expired";
  let l = Approval.list_view ~now:50.0 [ r ] in
  check (match l with `Assoc f -> List.assoc_opt "pending" f <> None | _ -> false) "list";
  check (Approval.clamp_ttl 10000 = 600) "ttl"

let () = test_approval (); print_endline "ok - approval"
