let _check b msg = if not b then failwith msg
let () =
  if not (Cell_bridge_gap_service.should_flag ~now:10.0 ~last_hb:1.0 ~gap_timeout:5.0) then failwith "flag";
  print_endline "ok - cell bridge gap service"
