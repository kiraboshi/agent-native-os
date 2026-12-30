let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_quota_health () =
  check (Quota_health_contract.health_url ~port:9 = "http://127.0.0.1:9/health") "url";
  check (Quota_health_contract.health_response ~body:"{\"ok\":true}" = Some (`Assoc [ ("ok", `Bool true) ])) "json";
  check (Quota_health_contract.provider ~quota:(`Assoc []) = "trymorse") "provider";
  check (List.length (Quota_health_contract.quota_run_argv ~binary:"b" ~rest:[ "serve" ] ~state:"/s") = 4) "argv";
  check (Quota_health_contract.health_timeout = 2.0) "timeout";
  check (Quota_health_contract.quota_state_dir ~cell_dir:"/c" = "/c/budget/quota-proxy") "dir"

let () = test_quota_health (); print_endline "ok - quota health contract"
