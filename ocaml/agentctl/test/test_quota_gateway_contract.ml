let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_quota_gateway () =
  check (Quota_gateway_contract.quota_state_dir ~cell_dir:"/c" = "/c/budget/quota-proxy") "state";
  check (Quota_gateway_contract.provider_key_path ~state:"/s" = "/s/provider.key") "key";
  check (Quota_gateway_contract.default_provider = "trymorse") "provider";
  check (Quota_gateway_contract.gateway_url ~env:(Some "http://x/") ~config:(`Assoc []) = Some "http://x") "url";
  check (Quota_gateway_contract.gateway_host_port ~url:"http://example:8080" = ("example", 8080)) "host";
  check (Quota_gateway_contract.parse_cli_json "{\"a\":1}" = Ok (`Assoc [ ("a", `Int 1) ])) "json";
  check (Quota_gateway_contract.egress_entry ~host:"h" ~port:1 = "h tcp 1") "egress"

let () = test_quota_gateway (); print_endline "ok - quota gateway contract"
