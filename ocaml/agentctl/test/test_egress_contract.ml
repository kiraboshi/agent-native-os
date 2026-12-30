let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_egress () =
  check (match Egress_contract.preflight_missing ~name:"agentctl" ~account_exists:true ~manifest_exists:true ~missing_binaries:[] with Ok () -> true | _ -> false) "ok";
  check (match Egress_contract.preflight_missing ~name:"agentctl" ~account_exists:false ~manifest_exists:true ~missing_binaries:[] with Error _ -> true | _ -> false) "missing";
  let script = Egress_contract.egress_nft_script ~mode:"egress" ~allow:[ "10.0.0.1" ] in
  check (String.contains script '1') "script";
  check (Egress_contract.egress_mode ~sandbox_policy:(Some (`Assoc [ ("network", `Assoc [ ("mode", `String "egress") ]) ])) ~session_network_mode:"isolated" = "egress") "mode";
  check (Egress_contract.egress_apply_argv ~nsenter:"nsenter" ~nft:"nft" ~netns_pid:42 |> List.length = 5) "argv";
  check (Egress_contract.egress_result ~mode:"isolated" ~applied:false <> Ok "isolated") "result"

let () = test_egress (); print_endline "ok - egress contract"
