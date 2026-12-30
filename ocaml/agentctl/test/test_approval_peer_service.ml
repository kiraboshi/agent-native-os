let check b msg = if not b then failwith msg
let () =
  check (Approval_peer_service.allowed ~server_uid:0 (Unix.socket Unix.PF_UNIX Unix.SOCK_STREAM 0) = false) "peer";
  check (match Approval_peer_service.check_display ~display:":0" ~session_displays:[":0"] with Error _ -> true | Ok () -> false) "display";
  print_endline "ok - approval peer service"
