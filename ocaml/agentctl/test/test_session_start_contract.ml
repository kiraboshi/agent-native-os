let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_start_contract () =
  check (Session_start_contract.required_processes ~network_mode:"isolated" ~atspi:true ~cua_mode:"bounded" |> List.length = 9) "required";
  check (Session_start_contract.already_running ~status:"running" ~alive:true) "already";
  check (Session_start_contract.chrome_window_visible ~app_names:[ "Chromium" ]) "window";
  check (not (Session_start_contract.chrome_window_visible ~app_names:[ "xterm" ])) "no window";
  check (Session_start_contract.cua_ready ~cua_alive:true ~cua_mode:"bounded" ~cua_browser_alive:false = false) "cua";
  check (List.length (Session_start_contract.stale_x_socket_paths ~display:98) = 2) "sockets";
  check (String.length (Session_start_contract.missing_bwrap_error ~path:"/b") > 0) "error"

let () = test_start_contract (); print_endline "ok - session start contract"
