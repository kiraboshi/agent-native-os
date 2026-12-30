let check b msg = if not b then failwith msg
let () =
  let ok = match Service_account_check_service.check ~account:"__missing__" ~stage_dir:"/tmp/no" with Error (needs_root, _) -> needs_root | Ok _ -> false in
  check ok "needs root";
  print_endline "ok - service account check service"
