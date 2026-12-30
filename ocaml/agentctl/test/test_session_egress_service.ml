let check b msg = if not b then failwith msg
let () =
  let s = Session_egress_service.nft_script ~mode:"isolated" ~allow:[] in
  check (String.length s > 10) "script";
  let r = Session_egress_service.apply ~data:(`Assoc [("network_mode",`String "host")]) in
  check (Json_util.bool_default "applied" r true = false) "host";
  print_endline "ok - session egress service"
