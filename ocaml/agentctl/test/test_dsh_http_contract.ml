let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_http () =
  check (Dsh_http_contract.http_url ~port:9 ~path:"/x" = "http://127.0.0.1:9/x") "url";
  check (Dsh_http_contract.connect_path ~token:"t" = "/connect?token=t&interactions=none") "path";
  check (Dsh_http_contract.lower_headers [ ("Set-Cookie", "a=b") ] = [ ("set-cookie", "a=b") ]) "headers";
  check (Dsh_http_contract.find_header [ ("SET-COOKIE", "a=b") ] "set-cookie" = Some "a=b") "find";
  check (Dsh_http_contract.cookie_value "a=b; Path=/" = "a=b") "cookie";
  check (Dsh_http_contract.connect_cookie [ ("set-cookie", "a=b; Path=/") ] = Ok "a=b") "connect cookie";
  check (Dsh_http_contract.connect_cookie [] = Error Dsh_http_contract.no_set_cookie_error) "no cookie";
  check (Dsh_http_contract.status_ok 200) "200";
  check (Dsh_http_contract.status_ok 302) "302";
  check (not (Dsh_http_contract.status_ok 401)) "401";
  check (Dsh_http_contract.connect_error ~code:401 ~body:(String.make 300 'x') = "/connect returned 401: " ^ String.make 200 'x') "truncate";
  check (Dsh_http_contract.default_timeout = 10.0) "timeout";
  check (Dsh_http_contract.rpc_timeout = 30.0) "rpc timeout";
  check (Dsh_http_contract.probe_timeout_extra = 5.0) "probe extra";
  check (Dsh_http_contract.no_launch_token_error = "no DSH launch token (is the cell DSH running? see run/dsh.log)") "token error"

let test_rpc () =
  let body = Dsh_http_contract.rpc_body ~rpc_id:"abc" ~method_:"session/create" ~args:(`Assoc [ ("request", `Assoc [ ("cwd", `String "/w") ]) ]) in
  check (Json_util.string_default "type" body "" = "client-request") "type";
  check (Json_util.string_default "rpcId" body "" = "abc") "id";
  let ok = `Assoc [ ("type", `String "server-response"); ("rpcId", `String "abc"); ("result", `Assoc [ ("ok", `Bool true); ("value", `Assoc [ ("sessionId", `String "s1") ]) ]) ] in
  (match Dsh_http_contract.rpc_result ~rpc_id:"abc" ok with
   | Ok v -> check (Json_util.string_default "sessionId" v "" = "s1") "value"
   | Error e -> fail "expected ok: %s" e);
  let bad = `Assoc [ ("type", `String "server-response"); ("rpcId", `String "other"); ("result", `Assoc []) ] in
  (match Dsh_http_contract.rpc_result ~rpc_id:"abc" bad with
   | Error e -> check (e = "rpcId mismatch") "mismatch"
   | Ok _ -> fail "expected mismatch");
  let err = `Assoc [ ("type", `String "server-response"); ("rpcId", `String "abc"); ("result", `Assoc [ ("ok", `Bool false); ("error", `Assoc [ ("code", `String "E"); ("message", `String "boom") ]) ]) ] in
  (match Dsh_http_contract.rpc_result ~rpc_id:"abc" err with
   | Error e -> check (e = "E: boom") "error"
   | Ok _ -> fail "expected error")

let () = test_http (); test_rpc (); print_endline "ok - dsh http contract"
