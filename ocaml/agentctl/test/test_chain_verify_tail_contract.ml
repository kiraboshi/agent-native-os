let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_tail () =
  check (Chain_verify_tail_contract.verify_missing "/c" |> fun j -> not (Json_util.bool_default "ok" j true)) "missing";
  check (Chain_verify_tail_contract.provision_script ~checkout_root:"/r" = "/r/scripts/provision-cell.sh") "script";
  check (Chain_verify_tail_contract.provision_script_flag_check = "--check") "flag";
  check (Json_util.bool_default "check" (Chain_verify_tail_contract.provision_script_check_response ~cell_id:"c" ~check:true ~rc:0 ~stdout:"" ~stderr:"") false) "response";
  check (Chain_verify_tail_contract.provision_script_apply_action = "cell.provision") "action"

let () = test_tail (); print_endline "ok - chain verify tail contract"
