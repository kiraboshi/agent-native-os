let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_argv () =
  let a = Msgboard_argv_contract.isolated_argv ~stage_src:"/s/src" ~stage_sp:"/s/sp" ~python:"/py" in
  check (List.length a = 3) "isolated";
  check (Msgboard_argv_contract.argv ~isolated:false ~stage_src:None ~stage_sp:None ~python:None ~binary:(Some "/m") = Some [ "/m" ]) "direct";
  check (Msgboard_argv_contract.prosody_path_encode "a-b.c" = "a%2db%2ec") "encode";
  check (Msgboard_argv_contract.shared_vhost_data_dir ~shared_xmpp_dir:"/x" ~domain:"c.cells.local" = "/x/data/c%2ecells%2elocal") "data";
  check (Msgboard_argv_contract.shared_vhost_cfg_path ~shared_xmpp_dir:"/x" ~cell_id:"c" = "/x/vhosts/c.cfg.lua") "cfg";
  check (Msgboard_argv_contract.shared_vhost_modules = [ "roster"; "sasl"; "mam"; "offline"; "cell_quota" ]) "modules"

let () = test_argv (); print_endline "ok - msgboard argv contract"
