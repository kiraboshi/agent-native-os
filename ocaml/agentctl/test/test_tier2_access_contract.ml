let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_tier2 () =
  check (Tier2_access_contract.sudoers_path ~cell_id:"c" = "/etc/sudoers.d/agentctl-cell-c") "sudoers";
  check (Tier2_access_contract.access_required ~tier:"service-account" ~uid:1000) "required";
  let a = Tier2_access_contract.controller_access ~tier:"service-account" ~uid:1000 ~cell_dir:"/c" ~owner:(Some 1000) ~sudoers_exists:true ~sudoers_readable:true in
  check (Json_util.bool_default "ok" a false) "ok";
  check (List.length (Tier2_access_contract.sudo_enter_argv ~netns_path:"/n") = 6) "argv";
  check (Tier2_access_contract.needs_root_exit = 3) "exit";
  check (Tier2_access_contract.service_account_tier = "service-account") "tier";
  let access =
    Tier2_access_contract.controller_access ~tier:"service-account" ~uid:1000 ~cell_dir:"/c"
      ~owner:(Some 1000) ~sudoers_exists:true ~sudoers_readable:true
  in
  let fields =
    Tier2_access_contract.provision_check_access ~cell_id:"c" ~tier:"service-account" ~uid:1000
      ~controller_access:access ~sudo_nsenter_ok:true
  in
  check (List.mem_assoc "controller_access" fields) "access field";
  check (not (List.mem_assoc "hint" fields)) "no hint when accessible";
  let fields =
    Tier2_access_contract.provision_check_access ~cell_id:"c" ~tier:"service-account" ~uid:1000
      ~controller_access:access ~sudo_nsenter_ok:false
  in
  check (List.mem_assoc "hint" fields) "hint when sudo fails"

let () = test_tier2 (); print_endline "ok - tier2 access contract"
