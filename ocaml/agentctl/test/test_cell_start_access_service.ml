let check b msg = if not b then failwith msg
let () =
  check (Cell_start_access_service.precheck ~cell_id:"c" ~cell:(`Assoc [ ("tier", `String "same-uid") ]) = None) "same-uid";
  print_endline "ok - cell start access service"
