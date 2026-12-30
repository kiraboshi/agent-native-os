let check b msg = if not b then failwith msg
let () =
  check (match Session_cua_call_service.parse_args "[]" with Error _ -> true | Ok _ -> false) "array";
  print_endline "ok - session cua call service"
