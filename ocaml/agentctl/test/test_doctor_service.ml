let check b msg = if not b then failwith msg
let () =
  let r = Doctor_service.run ~root:"/tmp/no" in
  check (Json_util.member "checks" r <> None) "checks";
  let i = Identity_service.run ~root:"/tmp/no" ~session:None in
  check (Json_util.member "root" i <> None) "identity";
  print_endline "ok - doctor service"
