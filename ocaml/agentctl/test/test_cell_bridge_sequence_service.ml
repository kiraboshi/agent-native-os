let _check b msg = if not b then failwith msg
let () =
  let s = Hashtbl.create 4 in
  if not (Cell_bridge_sequence_service.update ~state:s ~cell:"c-1" ~seq:2) then failwith "seq2";
  if Cell_bridge_sequence_service.update ~state:s ~cell:"c-1" ~seq:2 then failwith "dup";
  if not (Cell_bridge_sequence_service.update ~state:s ~cell:"c-1" ~seq:3) then failwith "seq3";
  print_endline "ok - cell bridge sequence service"
