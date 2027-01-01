let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let detail j = Json_util.string_default "detail" j ""
let ok j = Json_util.bool_default "ok" j false

let test_cell_doctor () =
  let c = Cell_doctor_contract.check ~name:"prosody" ~ok:true ~detail:"/usr/bin/prosody" ~required:true in
  check (Json_util.bool_default "ok" c false) "check";
  let r = Cell_doctor_contract.response ~checks:[ c ] in
  check (Json_util.bool_default "ok" r false) "response";
  let bad = Cell_doctor_contract.response ~checks:[ Cell_doctor_contract.check ~name:"nft" ~ok:false ~detail:"x" ~required:false ] in
  check (Json_util.bool_default "ok" bad false) "optional";
  check (Cell_doctor_contract.exit_code ~ok:false = 1) "exit";
  check (List.length Cell_doctor_contract.required_names = 7) "names"

let test_gateway_checks () =
  let c =
    Cell_doctor_contract.gateway_config_check ~url:"http://h:1" ~url_ok:true
      ~state_ok:true ~state_raw:"/s" ~source:"env"
  in
  check (ok c) "gateway config ok";
  check (detail c = "http://h:1 (env)") "gateway config detail";
  let c =
    Cell_doctor_contract.gateway_config_check ~url:"bad" ~url_ok:false
      ~state_ok:false ~state_raw:"" ~source:"config file"
  in
  check (not (ok c)) "gateway config bad";
  check (detail c = "bad (config file); invalid url (want http://host:port); state dir not set") "bad detail";
  check (Cell_doctor_contract.gateway_config_detail ~url:"bad" ~url_ok:false ~state_ok:false ~state_raw:"" ~source:"config file" = "bad (config file); invalid url (want http://host:port); state dir not set") "config detail helper";
  check (ok (Cell_doctor_contract.gateway_health_check ~url:"http://h:1" ~code:204)) "health";
  check (Cell_doctor_contract.gateway_health_detail ~url:"http://h:1" ~code:204 = "http://h:1/health HTTP 204") "health detail";
  check (not (ok (Cell_doctor_contract.gateway_health_check ~url:"http://h:1" ~code:500))) "health bad";
  check (not (ok (Cell_doctor_contract.gateway_unreachable_check ~url:"http://h:1" ~error:(String.make 200 'e')))) "unreachable";
  check (Cell_doctor_contract.gateway_unreachable_detail ~url:"http://h:1" ~error:(String.make 200 'e') = "http://h:1/health unreachable: " ^ String.make 120 'e') "unreachable detail";
  check (ok (Cell_doctor_contract.gateway_not_configured_check "gateway-bind" "not configured")) "not configured";
  check (ok (Cell_doctor_contract.gateway_health_not_configured_check "not configured")) "health not configured";
  check (ok (Cell_doctor_contract.gateway_bind_not_configured_check "not configured")) "bind not configured";
  check (Cell_doctor_contract.gateway_config_not_configured_detail = "not configured (per-cell quota proxy mode)") "config not configured";
  check (ok (Cell_doctor_contract.gateway_config_not_configured_check)) "config not configured check";
  check (detail (Cell_doctor_contract.gateway_config_not_configured_check) = "not configured (per-cell quota proxy mode)") "config not configured check detail";
  check (ok (Cell_doctor_contract.gateway_health_not_configured_default_check)) "health default not configured";
  check (ok (Cell_doctor_contract.gateway_bind_not_configured_default_check)) "bind default not configured";
  check (not (ok (Cell_doctor_contract.gateway_bind_check ~host:"10.200.0.1" ~port:80 ~reachable:false))) "bind";
  check (ok (Cell_doctor_contract.gateway_bind_check ~host:"127.0.0.1" ~port:80 ~reachable:true)) "bind ok";
  check (Cell_doctor_contract.gateway_bind_detail ~host:"127.0.0.1" ~port:80 ~reachable:true = "127.0.0.1:80 listening") "bind detail ok";
  check (not (ok (Cell_doctor_contract.cells_bridge_check ~ip_found:false ~present:false))) "bridge ip";
  check (Cell_doctor_contract.cells_bridge_ip_missing_detail = "ip(8) not found; agentctl-cells0 not present") "bridge ip missing detail";
  check (Cell_doctor_contract.gateway_not_configured_detail = "not configured") "gateway not configured detail";
  check (Cell_doctor_contract.cells_bridge_failed_detail ~error:(String.make 200 'e') = "agentctl-cells0 check failed: " ^ String.make 120 'e') "bridge error detail";
  check (not (ok (Cell_doctor_contract.cells_bridge_failed_check ~error:"boom"))) "bridge failed check";
  check (Cell_doctor_contract.cells_bridge_missing_detail = "agentctl-cells0 missing (run scripts/provision-cell.sh --apply --cell <id> as root)") "bridge missing detail";
  check (Cell_doctor_contract.cells_bridge_present_detail = "agentctl-cells0 present") "bridge present detail";
  check (ok (Cell_doctor_contract.cells_bridge_check ~ip_found:true ~present:true)) "bridge ok";
  check (ok (Cell_doctor_contract.provisioning_check ~tier2:[] ~failing:[])) "prov none";
  check (not (ok (Cell_doctor_contract.provisioning_check ~tier2:[ "c-1" ] ~failing:[ "c-1" ]))) "prov fail";
  check (ok (Cell_doctor_contract.provisioning_check ~tier2:[ "c-1" ] ~failing:[])) "prov ok";
  check (Cell_doctor_contract.default_detail ~name:"prosody" ~found:false = "not found on PATH") "default detail";
  check (Cell_doctor_contract.prosody_detail ~path:None = "not found on PATH (apt install prosody)") "prosody detail";
  check (Cell_doctor_contract.prosodyctl_detail ~path:None = "not found on PATH (apt install prosody)") "prosodyctl detail";
  check (Cell_doctor_contract.llmproxy_detail ~path:None = "llmproxy binary not found (nix build .#llmproxy)") "llmproxy detail";
  check (Cell_doctor_contract.shared_vhost_module_detail ~path:None = "mod_cell_quota.lua not found") "module detail";
  check (Cell_doctor_contract.msgboard_detail ~path:(Some "/mb") = "/mb") "msgboard detail";
  check (Cell_doctor_contract.bwrap_detail ~path:None = "not found on PATH (apt install bubblewrap)") "bwrap detail";
  check (Cell_doctor_contract.nft_detail ~path:None = "not found on PATH (apt install nftables)") "nft detail";
  check (Cell_doctor_contract.seccomp_detail ~ok:true = "BPF seccomp supported") "seccomp detail";
  check (Cell_doctor_contract.shared_vhost_module_present_detail ~path:"/mod.lua" = "/mod.lua") "module present detail";
  check (Cell_doctor_contract.provisioning_none_detail = "no tier-2 cells") "prov none detail";
  check (Cell_doctor_contract.provisioning_ok_detail ~tier2:[ "c-1"; "c-2" ] = "tier-2 cells provisioned: c-1, c-2") "prov ok detail";
  check (Cell_doctor_contract.provisioning_failed_detail ~failing:[ "c-1" ] = "not provisioned: c-1 (sudo scripts/provision-cell.sh --apply --cell <id>)") "prov fail detail"

let () =
  test_cell_doctor ();
  test_gateway_checks ();
  print_endline "ok - cell doctor contract"
