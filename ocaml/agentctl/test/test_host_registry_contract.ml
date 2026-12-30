let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_registry () =
  check (Host_registry_contract.host_state_names "/missing" = []) "missing";
  let r = Host_registry_contract.list_response ~hosts:[] in
  check (match Json_util.member "hosts" r with Some (`List []) -> true | _ -> false) "response";
  check (match Host_registry_contract.create_validation ~host_id:"h" ~network_policy:"isolated" ~service_account:None ~exists:false ~force:false with Ok () -> true | _ -> false) "valid";
  check (match Host_registry_contract.create_validation ~host_id:"h" ~network_policy:"bad" ~service_account:None ~exists:false ~force:false with Error _ -> true | _ -> false) "policy";
  check (match Host_registry_contract.create_validation ~host_id:"h" ~network_policy:"isolated" ~service_account:(Some "a") ~exists:false ~force:false with Error _ -> true | _ -> false) "root";
  check (match Host_registry_contract.create_validation ~host_id:"h" ~network_policy:"isolated" ~service_account:None ~exists:true ~force:false with Error _ -> true | _ -> false) "exists"

let () = test_registry (); print_endline "ok - host registry contract"
