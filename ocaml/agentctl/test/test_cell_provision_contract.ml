let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_provision () =
  check (Cell_provision_contract.effective_check ~check:false ~uninstall:false ~apply:false) "default";
  check (not (Cell_provision_contract.effective_check ~check:false ~uninstall:false ~apply:true)) "apply";
  let r = Cell_provision_contract.check_response ~cell_id:"c" ~check:true ~rc:0 ~stdout:"ok" ~stderr:"" in
  check (Json_util.bool_default "check" r false) "check";
  let access = `Assoc [ ("ok", `Bool false) ] in
  let fields = Tier2_access_contract.provision_check_access ~cell_id:"c" ~tier:"service-account" ~uid:1000 ~controller_access:access ~sudo_nsenter_ok:false in
  let r = Cell_provision_contract.check_response_with_access ~cell_id:"c" ~check:true ~rc:0 ~stdout:"ok" ~stderr:"" ~access_fields:fields in
  check (match Json_util.member "controller_access" r with Some _ -> true | None -> false) "access field";
  check (match Json_util.member "hint" r with Some _ -> true | None -> false) "hint";
  check (Cell_provision_contract.needs_root_exit = 3) "root";
  check (Cell_provision_contract.apply_flag = "--apply") "flag";
  check (Cell_provision_contract.provisioned_status = "provisioned") "status";
  let cell =
    `Assoc
      [
        ("status", `String "created");
        ("tier", `String "same-uid");
        ("isolation", `Assoc [ ("kept", `Bool true) ]);
      ]
  in
  let updated =
    Cell_provision_contract.apply_state_update ~cell ~rc:0 ~uninstall:false
      ~tier:"same-uid" ~active:true ~cgroup_applied:true ~seccomp_supported:true
  in
  check (Json_util.string_default "status" updated "" = "provisioned") "promoted";
  let iso = Option.get (Json_util.member "isolation" updated) in
  check (Json_util.bool_default "mount_ns" iso false) "isolation";
  check (Json_util.bool_default "kept" iso false) "preserved";
  let failed =
    Cell_provision_contract.apply_state_update ~cell ~rc:1 ~uninstall:false
      ~tier:"same-uid" ~active:true ~cgroup_applied:true ~seccomp_supported:true
  in
  check (Json_util.string_default "status" failed "" = "created") "failed unchanged"

let () = test_provision (); print_endline "ok - cell provision contract"
