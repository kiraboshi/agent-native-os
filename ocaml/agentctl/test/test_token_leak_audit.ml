let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_token_audit () =
  let tok = "fbt_0123456789abcdef.abcdefghijklmnopqrstuvwxyz" in
  check (Token_leak_audit.has_token tok) "has token";
  check (not (Token_leak_audit.has_token "hello")) "no token";
  let h = Token_leak_audit.hit ~channel:"general" ~message_id:"1" in
  check (Json_util.string_default "channel" h "" = "general") "hit";
  let r = Token_leak_audit.response ~cell_id:"c" ~leaks:[ h ] in
  check (Json_util.int_default "count" r 0 = 1) "response";
  check (Token_leak_audit.scanned_channels = [ "general"; "tasks"; "alerts" ]) "channels";
  check (Token_leak_audit.max_blob_bytes = 8 * 1024 * 1024) "bytes"

let () = test_token_audit (); print_endline "ok - token leak audit"
