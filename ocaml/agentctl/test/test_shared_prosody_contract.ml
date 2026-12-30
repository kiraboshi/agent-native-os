let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_shared_prosody () =
  let s = Shared_prosody_contract.vhost_snippet ~domain:"d" ~data_dir:"/data" ~accounts_max:50 ~bytes_max:100 ~cell_id:"c" in
  check (String.length s > 0) "snippet";
  let cfg = Shared_prosody_contract.shared_cfg ~plugin_paths:"/p" ~shared_dir:"/s" ~includes:[ "/i" ] in
  check (String.length cfg > 0) "cfg";
  let a = Shared_prosody_contract.accounting ~cell_id:"c" ~data_dir:"/d" ~accounts:1 ~bytes:2 in
  check (Json_util.int_default "accounts" a 0 = 1) "accounting";
  let b = Shared_prosody_contract.budget ~accounts:51 ~accounts_max:50 ~bytes:0 ~bytes_max:100 in
  check (not (Json_util.bool_default "ok" b true)) "budget";
  check (Shared_prosody_contract.shared_mode ~xmpp:(`Assoc [ ("mode", `String "shared-vhost") ])) "mode";
  check (Shared_prosody_contract.default_accounts_max = 50) "default"

let () = test_shared_prosody (); print_endline "ok - shared prosody contract"
