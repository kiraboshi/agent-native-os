let _check b msg = if not b then failwith msg
let () =
  if Cell_quota_egress_service.entry ~url:"http://10.200.0.1:18080" <> "10.200.0.1 tcp 18080" then failwith "entry";
  print_endline "ok - cell quota egress service"
