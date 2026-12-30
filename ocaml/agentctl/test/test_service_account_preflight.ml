let check b msg = if not b then failwith msg
let () =
  (match Service_account_preflight.check ~name:"__definitely_missing__" ~stage_dir:"/tmp/no" with Error (needs, _) -> check needs "needs root" | Ok _ -> failwith "unexpected");
  print_endline "ok - service account preflight"
