let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_envelope () =
  check (Cell_api_envelope.action_needs_cell_id "status") "needs";
  check (match Cell_api_envelope.validate_params ~action:"status" ~cell_id:None ~text:None ~command:[] ~confirm:None ~yes:false with Error _ -> true | _ -> false) "id error";
  check (match Cell_api_envelope.validate_params ~action:"prompt" ~cell_id:(Some "c") ~text:None ~command:[] ~confirm:None ~yes:false with Error _ -> true | _ -> false) "prompt";
  check (match Cell_api_envelope.validate_params ~action:"destroy" ~cell_id:(Some "c") ~text:None ~command:[] ~confirm:(Some "c") ~yes:false with Ok () -> true | _ -> false) "confirm";
  let n = Cell_api_envelope.normalize ~rc:1 ~out:"{\"ok\":true}" ~err:"" in
  check (Json_util.bool_default "ok" n true = false) "rc fail";
  let r = Cell_api_envelope.response ~id:(Some (`Int 1)) ~out:(Json_util.with_ok true (`Assoc [])) in
  check (match r with `Assoc f -> List.mem_assoc "out" f | _ -> false) "response"

let () = test_envelope (); print_endline "ok - cell api envelope"
