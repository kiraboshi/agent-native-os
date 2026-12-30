let check b msg = if not b then failwith msg
let () =
  let r = Cell_doctor_service.run () in
  check (Json_util.member "checks" r <> None) "checks";
  print_endline "ok - cell doctor service"
