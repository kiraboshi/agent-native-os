let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_ui () =
  check (Approval_ui_contract.normalize_display (Some " :1 ") = ":1") "display";
  check (Approval_ui_contract.refuses_agent_display ~display:":98" ~session_displays:[ ":98" ]) "refuse";
  check (Approval_ui_contract.request_timeout ~ttl:5 = 15) "timeout";
  check (Approval_ui_contract.request_ttl 99999 = 3600) "ttl";
  check (Approval_ui_contract.request_exit ~ok:false = 1) "exit";
  check (Approval_ui_contract.ui_mode ~no_gui:true = false) "gui"

let () = test_ui (); print_endline "ok - approval ui contract"
