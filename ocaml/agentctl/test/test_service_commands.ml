let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_commands () =
  let x = Service_commands.xvfb ~xvfb:"/bin/Xvfb" ~display:":98" ~screen:"1280x800x24" ~xauthority:"/tmp/xauth" in
  check (List.mem "-nolisten" x) "xvfb";
  let h = Service_commands.http ~python:"python3" ~port:18765 ~www_dir:"/www" in
  check (List.mem "http.server" h) "http";
  let d = Service_commands.dbus ~dbus_daemon:"dbus" ~socket:"/tmp/s" ~config:(Some "/etc/c") in
  check (List.mem "--config-file=/etc/c" d) "dbus";
  let c = Service_commands.chrome ~chrome:"chrome" ~display:":98" ~profile:"/p" ~cdp_port:9225 ~user_agent:"ua" in
  check (List.mem "--remote-debugging-port=9225" c) "chrome";
  check (Service_commands.wm ~wm:"xfwm4" ~display:":98" |> List.length = 3) "wm"

let () = test_commands (); print_endline "ok - service commands"
