let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_watch () =
  check (Cell_status_watch.live_keys = [ "dsh_pid"; "prosody_pid"; "msgboard_pid" ]) "keys";
  let l = Cell_status_watch.live_record ~dsh_pid:(Some 1) ~prosody_pid:None ~msgboard_pid:None in
  check (Cell_status_watch.any_live ~live:l) "live";
  check (Cell_status_watch.status_state ~status:"active" ~audit_verified:None ~mirror_lag:0 ~live:l ~memory_pressure:0 ~oom_kill:0 ~shared_budget_ok:true = "active") "state";
  check (Cell_status_watch.watch_default_interval = 2.0) "interval";
  check (Cell_status_watch.pid_sources ~cell_dir:"/c" ~name:"dsh" = [ "/c/run/dsh.pid" ]) "dsh"

let () = test_watch (); print_endline "ok - cell status watch"
