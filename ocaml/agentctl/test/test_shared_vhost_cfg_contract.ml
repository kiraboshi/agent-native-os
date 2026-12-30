let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_shared_cfg () =
  check (Shared_vhost_cfg_contract.shared_xmpp_dir ~runtime:"/r" = "/r/xmpp-shared") "dir";
  check (Shared_vhost_cfg_contract.shared_cfg ~runtime:"/r" = "/r/xmpp-shared/prosody.cfg.lua") "cfg";
  check (Shared_vhost_cfg_contract.shared_pid ~runtime:"/r" = "/r/xmpp-shared/prosody.pid") "pid";
  let s = Shared_vhost_cfg_contract.render_vhost_cfg ~domain:"d" ~cell_id:"c" ~data_dir:"/d" ~accounts_max:1 ~bytes_max:2 in
  check (String.length s > 0) "render";
  check (Json_util.bool_default "ok" (Shared_vhost_cfg_contract.shared_vhost_budget ~ok:true ~reason:None ~over:[] ~accounts:0 ~accounts_max:1 ~bytes:0 ~bytes_max:2) false) "budget";
  check (Shared_vhost_cfg_contract.shared_accounts_max = 50) "max"

let () = test_shared_cfg (); print_endline "ok - shared vhost cfg contract"
