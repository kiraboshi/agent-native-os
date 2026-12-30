let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_account () =
  let r = Service_account.service_check_response ~name:"agentctl" ~uid:1000 ~gid:1000 ~stage_dir:"/var/lib/agentctl-service" in
  check (Json_util.int_default "uid" r 0 = 1000) "uid";
  check (Service_account.valid_host_id "host-1") "host";
  check (not (Service_account.valid_host_id "bad host")) "bad host";
  check (Service_account.valid_network_policy "egress") "policy";
  check (Service_account.service_check_error ~needs_root:true = 3) "root";
  check (Service_account.service_check_error ~needs_root:false = 1) "other"

let () = test_account (); print_endline "ok - service account"
