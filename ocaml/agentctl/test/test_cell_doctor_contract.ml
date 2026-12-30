let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_cell_doctor () =
  let c = Cell_doctor_contract.check ~name:"prosody" ~ok:true ~detail:"/usr/bin/prosody" ~required:true in
  check (Json_util.bool_default "ok" c false) "check";
  let r = Cell_doctor_contract.response ~checks:[ c ] in
  check (Json_util.bool_default "ok" r false) "response";
  let bad = Cell_doctor_contract.response ~checks:[ Cell_doctor_contract.check ~name:"nft" ~ok:false ~detail:"x" ~required:false ] in
  check (Json_util.bool_default "ok" bad false) "optional";
  check (Cell_doctor_contract.exit_code ~ok:false = 1) "exit";
  check (List.length Cell_doctor_contract.required_names = 7) "names"

let () = test_cell_doctor (); print_endline "ok - cell doctor contract"
