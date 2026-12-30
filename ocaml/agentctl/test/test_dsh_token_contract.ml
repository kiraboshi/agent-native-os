let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_token () =
  check (Dsh_token_contract.web_line_pattern <> "") "pattern";
  check (Dsh_token_contract.find_tokens "dsh web: http://127.0.0.1:1/?token=abc" = [ "abc" ]) "find";
  check (Dsh_token_contract.latest_token ~dsh_log:"dsh web: http://x/?token=a" ~supervisor_log:"dsh web: http://x/?token=b" = Some "a") "latest";
  check (Dsh_token_contract.token_path ~cell_dir:"/c" = "/c/dsh-token") "path";
  check (Dsh_token_contract.web_port ~isolated:true ~dsh_web:9 = 3110) "port";
  check (Dsh_token_contract.token_mode = 0o600) "mode"

let () = test_token (); print_endline "ok - dsh token contract"
