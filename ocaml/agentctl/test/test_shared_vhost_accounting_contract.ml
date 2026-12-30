let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_accounting () =
  let a = Shared_vhost_accounting_contract.accounting_record ~cell_id:"c" ~data_dir:"/d" ~accounts:1 ~bytes:2 in
  check (Json_util.int_default "bytes" a 0 = 2) "accounting";
  let b = Shared_vhost_accounting_contract.budget_record ~accounts:51 ~accounts_max:50 ~bytes:0 ~bytes_max:100 in
  check (not (Json_util.bool_default "ok" b true)) "budget";
  check (Shared_vhost_accounting_contract.is_shared_cell ~xmpp:(`Assoc [ ("mode", `String "shared-vhost") ])) "mode";
  check (Shared_vhost_accounting_contract.default_accounts_max = 50) "default";
  check (Shared_vhost_accounting_contract.status_subcommands = [ "status"; "render"; "check"; "start"; "stop" ]) "subs"

let () = test_accounting (); print_endline "ok - shared vhost accounting contract"
