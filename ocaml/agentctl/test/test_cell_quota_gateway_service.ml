let _check b msg = if not b then failwith msg
let () =
  ignore (Cell_quota_gateway_service.gateway_url ());
  ignore (Cell_quota_gateway_service.gateway_state ());
  print_endline "ok - cell quota gateway service"
