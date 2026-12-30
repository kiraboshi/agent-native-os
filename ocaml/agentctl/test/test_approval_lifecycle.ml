let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_lifecycle () =
  check (Approval_lifecycle.parse_ttl "0" = 1) "min";
  check (Approval_lifecycle.parse_ttl "99999" = 3600) "max";
  check (Approval_lifecycle.parse_ttl "bad" = 600) "default";
  let m = Approval_lifecycle.new_request_message ~id:"ap-1" ~nonce:"n" ~action:"a" ~detail:"d" ~agent:"" ~session:None ~created_at:"now" ~expires_at:1.0 ~expires_at_iso:"iso" in
  check (Json_util.string_default "status" m "" = "pending") "pending";
  check (Approval_lifecycle.peer_uid_allowed ~peer_uid:1 ~server_uid:1) "peer";
  check (not (Approval_lifecycle.peer_uid_allowed ~peer_uid:2 ~server_uid:1)) "peer deny";
  check (Json_util.bool_default "ok" (Approval_lifecycle.answer_response ~id:"ap-1" ~status:"approved") false) "answer"

let () = test_lifecycle (); print_endline "ok - approval lifecycle"
