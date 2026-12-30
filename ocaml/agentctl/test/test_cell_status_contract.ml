let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_status () =
  let l = Cell_status_contract.live_pids ~dsh_pid:(Some 1) ~prosody_pid:None in
  check (Json_util.int_default "dsh_pid" l 0 = 1) "live";
  check (Cell_status_contract.any_live ~dsh_pid:(Some 1) ~prosody_pid:None) "any";
  check (Cell_status_contract.status_state ~stored:"active" ~audit_failed:false ~mirror_lag:0 ~active_live:false ~memory_pressure:0.0 ~oom_kill:0 ~shared_ok:true = "DEGRADED") "degraded";
  let o = Cell_status_contract.status_fields ~cell_id:"c" ~state:"active" ~live:l ~tier:"same-uid" ~mirror_integrity:"best" ~isolation_caveat:None ~isolation:None ~cgroup:None ~health:(`Assoc []) ~ports:(`Assoc []) ~xmpp_domain:"d" ~budget:(`Assoc []) in
  check (Json_util.string_default "cell_id" o "" = "c") "output";
  check (Cell_status_contract.watch_interval "bad" = 2.0) "interval"

let () = test_status (); print_endline "ok - cell status contract"
