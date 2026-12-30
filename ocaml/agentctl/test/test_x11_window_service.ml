let check b msg = if not b then failwith msg
let () =
  check (X11_window_service.parse_hex "0x1a2b" = Some 6699) "hex";
  check (X11_window_service.parse_pid "_NET_WM_PID(CARDINAL) = 1234" = Some 1234) "pid";
  print_endline "ok - x11 window service"
