let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_proxy () =
  check (Json_util.string_default "skipped" (Quota_proxy_contract.gateway_skipped ~gateway:"g") "" = "shared-gateway") "skip";
  check (Json_util.bool_default "already_running" (Quota_proxy_contract.already_running ~port:1) false) "running";
  check (List.length (Quota_proxy_contract.serve_argv ~binary:"b" ~port:1 ~state:"/s") = 8) "argv";
  check (Quota_proxy_contract.gateway_key_path ~cell_dir:"/c" = "/c/dsh-home/quota-key.txt") "key";
  check (Quota_proxy_contract.gateway_key_principal ~cell_id:"c" = "cell-c") "principal";
  check (Quota_proxy_contract.proxy_base_path ~port:9 = "http://127.0.0.1:9/v1") "base";
  check (Quota_proxy_contract.gateway_base_path ~gateway:"http://g" ~provider:"p" = "http://g/p/p") "gateway";
  check (Quota_proxy_contract.proxy_wait_timeout = 15.0) "timeout"

let () = test_proxy (); print_endline "ok - quota proxy contract"
