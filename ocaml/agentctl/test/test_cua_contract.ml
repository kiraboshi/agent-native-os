let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_allowlist () =
  check (Session_commands.is_allowed_tool "browser_prepare") "browser";
  check (Session_commands.is_allowed_tool "click") "desktop";
  check (not (Session_commands.is_allowed_tool "rm -rf")) "denied";
  let r = Session_commands.tool_not_allowlisted ~tool:"x" in
  check (Json_util.bool_default "refused" r false) "refused";
  check (Json_util.int_default "_exit" r 0 = 1) "exit";
  let refusal = Option.get (Json_util.member "refusal" r) in
  check (Json_util.string_default "code" refusal "" = "tool_not_allowlisted") "code"

let test_socket () =
  check
    (Session_commands.cua_socket ~cua_mode:"bounded" ~tool:"browser_prepare"
       ~socket:None ~cua_socket:"/cua.sock" ~cua_browser_socket:"/browser.sock"
     = "/browser.sock")
    "bounded browser";
  check
    (Session_commands.cua_socket ~cua_mode:"bounded" ~tool:"click"
       ~socket:None ~cua_socket:"/cua.sock" ~cua_browser_socket:"/browser.sock"
     = "/cua.sock")
    "bounded desktop";
  check
    (Session_commands.cua_socket ~cua_mode:"standard" ~tool:"browser_prepare"
       ~socket:(Some "/explicit.sock") ~cua_socket:"/cua.sock"
       ~cua_browser_socket:"/browser.sock"
     = "/explicit.sock")
    "explicit socket"

let test_command () =
  let argv =
    Session_commands.cua_command ~driver:"cua-driver" ~tool:"click"
      ~args_json:"{\"x\":1}" ~socket:"/s.sock" ~screenshot_out:(Some "/out.png")
  in
  check (argv = [ "cua-driver"; "call"; "click"; "{\"x\":1}"; "--screenshot-out-file"; "/out.png"; "--socket"; "/s.sock" ]) "argv";
  let argv =
    Session_commands.cua_command ~driver:"cua-driver" ~tool:"click"
      ~args_json:"{}" ~socket:"/s.sock" ~screenshot_out:None
  in
  check (List.mem "--screenshot-out-file" argv = false) "no screenshot"

let test_response () =
  let r = Session_commands.cua_response ~exit_code:0 ~stdout_json:(Some "{\"ok\":true}") in
  check (Json_util.bool_default "ok" r false) "ok";
  check (Json_util.int_default "_exit" r 9 = 0) "exit";
  let r = Session_commands.cua_response ~exit_code:2 ~stdout_json:(Some "not json") in
  check (Json_util.string_default "raw_stdout" r "" = "not json") "raw";
  check (Json_util.int_default "_exit" r 0 = 2) "exit2";
  let refusal =
    Session_commands.cua_refusal_from_stderr ~exit_code:1 ~refusal:false
      ~stderr:"Permission denied"
  in
  check (Json_util.bool_default "refused" refusal false) "stderr refusal"

let () =
  test_allowlist ();
  test_socket ();
  test_command ();
  test_response ();
  print_endline "ok - cua contract"
