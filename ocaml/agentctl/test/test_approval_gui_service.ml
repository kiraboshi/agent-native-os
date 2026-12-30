let check b msg = if not b then failwith msg
let () =
  let t = Approval_gui_service.prompt_text ~agent:"a" ~session:(Some "s") ~action:"act" ~detail:"d" ~nonce:"n" in
  check (String.length t > 10) "text";
  print_endline "ok - approval gui service"
