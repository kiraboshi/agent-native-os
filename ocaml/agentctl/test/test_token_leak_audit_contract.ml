let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_token () =
  check (Token_leak_audit_contract.is_token_text "x fbt_0123456789abcdef.abcdefghijklmnopqrstuv") "shape";
  check (not (Token_leak_audit_contract.is_token_text "hello")) "no";
  check (Token_leak_audit_contract.cred_id_of_token "fbt_0123456789abcdef.abcdefghijklmnopqrstuv" = Some "0123456789abcdef") "cred";
  let r = Token_leak_audit_contract.audit_response ~cell_id:"c" ~leaks:[ `Assoc [] ] in
  check (Json_util.int_default "count" r 0 = 1) "count";
  check (Token_leak_audit_contract.token_audit_channels = [ "general"; "tasks"; "alerts" ]) "channels";
  check (Token_leak_audit_contract.token_audit_message_limit = 200) "limit"

let () = test_token (); print_endline "ok - token leak audit contract"
