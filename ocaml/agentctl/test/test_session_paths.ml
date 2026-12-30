let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_paths () =
  check (Session_paths.home "/s" = "/s/home") "home";
  check (Session_paths.cua_socket "s" = "/tmp/agentctl-s.sock") "cua";
  check (Session_paths.dbus_socket "s" = "/tmp/agentctl-s-dbus.sock") "dbus";
  check (Session_paths.pid_file "/s" "dbus" = "/s/logs/dbus.pid") "pid";
  check (Session_paths.state_path "/s" = "/s/state.json") "state";
  check (Session_paths.display (`Assoc [ ("display", `Int 98) ]) = ":98") "display";
  check (Session_paths.cgroup_path (`Assoc [ ("cgroup", `Assoc [ ("enabled", `Bool false) ]) ]) = None) "cgroup"

let () = test_paths (); print_endline "ok - session paths"
