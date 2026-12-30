let check b msg = if not b then failwith msg
let () =
  let a = Session_credentials_service.setpriv_args 1000 1000 in
  check (List.hd a = "setpriv") "setpriv";
  let r = Session_credentials_service.record ~data:(`Assoc []) in
  check (Json_util.bool_default "ok" r false) "record";
  print_endline "ok - session credentials service"
