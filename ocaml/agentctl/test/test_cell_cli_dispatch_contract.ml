let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_dispatch () =
  check (Cell_cli_dispatch_contract.action_known "fleet") "known";
  check (match Cell_cli_dispatch_contract.dispatch_sub ~action:"comms" ~sub:"start" with Ok "start" -> true | _ -> false) "comms";
  check (match Cell_cli_dispatch_contract.dispatch_sub ~action:"dsh" ~sub:"bogus" with Error _ -> true | _ -> false) "dsh";
  check (match Cell_cli_dispatch_contract.dispatch_sub ~action:"bogus" ~sub:"" with Error _ -> true | _ -> false) "unknown";
  check (List.length Cell_cli_dispatch_contract.all_actions = 24) "actions";
  check (Cell_cli_dispatch_contract.requires_sub "comms") "requires"

let () = test_dispatch (); print_endline "ok - cell cli dispatch contract"
