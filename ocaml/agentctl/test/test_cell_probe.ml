let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_probe () =
  check (Cell_probe.probe_id ~pid:42 ~suffix:"abc" = "p-42-abc") "id";
  let s = Cell_probe.port_probe_script ~host:"127.0.0.1" ~port:5222 ~timeout:0.5 in
  check (String.contains s '5') "script";
  check (Cell_probe.port_probe_open "open\n") "open";
  check (not (Cell_probe.port_probe_open "closed\n")) "closed";
  check (Cell_probe.probe_timeout_rc = 124) "timeout";
  check (Cell_probe.probe_cleanup_required) "cleanup"

let () = test_probe (); print_endline "ok - cell probe"
