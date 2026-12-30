let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_tier2 () =
  check (Tier2_access_contract.sudoers_path ~cell_id:"c" = "/etc/sudoers.d/agentctl-cell-c") "sudoers";
  check (Tier2_access_contract.access_required ~tier:"service-account" ~uid:1000) "required";
  let a = Tier2_access_contract.controller_access ~tier:"service-account" ~uid:1000 ~cell_dir:"/c" ~owner:(Some 1000) ~sudoers_exists:true ~sudoers_readable:true in
  check (Json_util.bool_default "ok" a false) "ok";
  check (List.length (Tier2_access_contract.sudo_enter_argv ~netns_path:"/n") = 6) "argv";
  check (Tier2_access_contract.needs_root_exit = 3) "exit";
  check (Tier2_access_contract.service_account_tier = "service-account") "tier"

let () = test_tier2 (); print_endline "ok - tier2 access contract"
