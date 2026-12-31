let check b msg = if not b then failwith msg
let () =
  check (Cell_provision_access_service.access_fields ~cell_id:"c" ~cell:(`Assoc [ ("tier", `String "same-uid") ]) = []) "same uid";
  print_endline "ok - cell provision access service"
