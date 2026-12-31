let check b msg = if not b then failwith msg
let () =
  check (Approval_timeout_service.timeout_for ~expires_at:100.0 ~now:0.0 = 100.0) "timeout";
  check (Approval_timeout_service.expired ~expires_at:1.0 ~now:2.0) "expired";
  print_endline "ok - approval timeout service"
