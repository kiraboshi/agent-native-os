let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_host_create () =
  check (Host_create_contract.display_base None = 200) "display";
  check (Host_create_contract.port_base None = 20000) "port";
  check (Host_create_contract.network_policy None = "isolated") "policy";
  check (Host_create_contract.valid_network_policy "egress") "valid";
  check (Host_create_contract.lock_name ~host_id:"h" = ".h.lock") "lock";
  check (Host_create_contract.state_mode ~service_account:(Some "a") = 0o640) "mode";
  check (Host_create_contract.requires_service_root (Some "a")) "root";
  let s = Host_create_contract.host_state ~host_id:"h" ~created_at:"now" ~root:"/r" ~runtime:"/rt" ~service_account:None ~display_base:200 ~port_base:20000 ~network_policy:"isolated" ~stage_dir:"/s" in
  check (Json_util.string_default "id" s "" = "h") "state"

let () = test_host_create (); print_endline "ok - host create contract"
