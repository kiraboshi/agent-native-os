let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_accounting () =
  check (Shared_vhost_accounting_contract.default_accounts_max = 50) "max";
  let b = Shared_vhost_accounting_contract.budget ~accounts:51 ~bytes:0 ~accounts_max:50 ~bytes_max:100 in
  check (not (Json_util.bool_default "ok" b true)) "budget";
  let a = Shared_vhost_accounting_contract.accounting ~cell_id:"c" ~data_dir:"/d" ~accounts:1 ~bytes:2 in
  check (Json_util.int_default "accounts" a 0 = 1) "accounting";
  check (Shared_vhost_accounting_contract.count_accounts ~files:[ "a.dat"; "b.txt" ] = 1) "count";
  check (Shared_vhost_accounting_contract.accounts_max ~xmpp:(`Assoc [ ("shared_accounts_max", `Int 7) ]) = 7) "max lookup";
  check (Shared_vhost_accounting_contract.total_bytes ~sizes:[ 1; 2 ] = 3) "bytes"

let () = test_accounting (); print_endline "ok - shared vhost accounting contract"
