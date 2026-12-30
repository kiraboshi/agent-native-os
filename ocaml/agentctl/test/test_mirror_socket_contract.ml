let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_mirror_socket () =
  check (Json_util.int_default "appended" (Mirror_socket_contract.listen_response ~appended:2) 0 = 2) "response";
  let s = Mirror_socket_contract.encode_request ~cell_id:"c" ~cell_rec:(`Assoc [ ("seq", `Int 1) ]) in
  check (String.length s > 0) "encode";
  check (Mirror_socket_contract.decode_request "{\"cell_id\":\"c\",\"cell_rec\":{\"seq\":1}}" <> None) "decode";
  check (Mirror_socket_contract.socket_mode = 0o660) "mode";
  check (Mirror_socket_contract.listen_backlog = 8) "backlog";
  check (Mirror_socket_contract.client_timeout = 2.0) "timeout"

let () = test_mirror_socket (); print_endline "ok - mirror socket contract"
