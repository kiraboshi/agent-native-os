let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_probe () =
  check (Probe_contract.default_wait_timeout = 15.0 && Probe_contract.default_wait_interval = 0.2) "defaults";
  check (Probe_contract.port_bind_host = "127.0.0.1") "host";
  check (Probe_contract.port_open_result ~connected:true) "open";
  check (Probe_contract.port_free_result ~bound:true) "free";
  check (List.length (Probe_contract.netns_probe_argv ~nsenter:"n" ~python:"p" ~netns_pid:1 ~port:2) = 6) "argv";
  check (Probe_contract.wait_elapsed ~now:1.0 ~deadline:2.0) "wait"

let () = test_probe (); print_endline "ok - probe contract"
