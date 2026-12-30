let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_dsh_commands () =
  check (Dsh_web_commands.web_port ~isolated:true ~cell_ports:(`Assoc [ ("dsh_web", `Int 1) ]) = 6160) "port";
  check (Dsh_web_commands.token_path ~cell_dir:"/c" = "/c/dsh-token") "token";
  check (Dsh_web_commands.latest_token ~texts:[ "dsh web: http://127.0.0.1:1/?token=abc" ] = Some "abc") "parse";
  check (List.assoc "cookie" (Dsh_web_commands.http_headers [ ("Cookie", "x" ) ]) = "x") "headers";
  check (Json_util.string_default "cell" (Dsh_web_commands.prompt_response ~cell_id:"c" ~accepted:true ~session_id:"s" ~request_id:"r") "" = "c") "response";
  check (Json_util.bool_default "ok" (Dsh_web_commands.session_response ~cell_id:"c" ~session_id:"s") false) "session";
  check (Dsh_web_commands.prompt_timeout_default = 30.0) "timeout"

let () = test_dsh_commands (); print_endline "ok - dsh web commands"
