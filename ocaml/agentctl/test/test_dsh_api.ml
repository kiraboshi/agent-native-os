let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let response status headers body = Dsh_api.{ status; headers; body }

let test_connect () =
  let r = response 302 [ ("Set-Cookie", "dsh=abc; HttpOnly") ] "" in
  check (Dsh_api.connect_cookie r = Ok "dsh=abc") "cookie";
  let r = response 200 [] "" in
  check (match Dsh_api.connect_cookie r with Error _ -> true | _ -> false) "no cookie";
  let r = response 401 [] "no" in
  check (match Dsh_api.connect_cookie r with Error _ -> true | _ -> false) "status";
  check (Dsh_api.connect_path "a b" = "/connect?token=a%20b&interactions=none") "path"

let test_rpc () =
  let args = Dsh_api.ensure_session_request ~workspace:"/cell/workspace" in
  let body = Dsh_api.rpc_body ~rpc_id:"rpc-1" ~endpoint:"session/create" ~args in
  check (Json_util.string_default "type" body "" = "client-request") "type";
  check (Json_util.string_default "method" body "" = "session/create") "method";
  let good = response 200 [] (Yojson.Safe.to_string (`Assoc [ ("type", `String "server-response"); ("rpcId", `String "rpc-1"); ("result", `Assoc [ ("ok", `Bool true); ("value", `Assoc [ ("sessionId", `String "s-1") ]) ]) ])) in
  let r = Dsh_api.parse_rpc_response ~endpoint:"session/create" ~rpc_id:"rpc-1" good in
  check (match r with Ok v -> Dsh_api.session_id_from_value v.value = Ok "s-1" | _ -> false) "value";
  let bad = response 200 [] (Yojson.Safe.to_string (`Assoc [ ("type", `String "server-response"); ("rpcId", `String "other"); ("result", `Assoc [ ("ok", `Bool true) ]) ])) in
  check (match Dsh_api.parse_rpc_response ~endpoint:"x" ~rpc_id:"rpc-1" bad with Error e -> String.contains e 'r' | _ -> false) "rpc mismatch";
  let failed = response 200 [] (Yojson.Safe.to_string (`Assoc [ ("type", `String "server-response"); ("rpcId", `String "rpc-1"); ("result", `Assoc [ ("ok", `Bool false); ("error", `Assoc [ ("code", `String "e"); ("message", `String "bad") ]) ]) ])) in
  check (match Dsh_api.parse_rpc_response ~endpoint:"x" ~rpc_id:"rpc-1" failed with Error _ -> true | _ -> false) "rpc error"

let test_prompt () =
  let body = Dsh_api.prompt_request ~request_id:"r-1" ~session_id:"s-1" ~mode:"queue" ~text:"hi" in
  let request = match Json_util.member "request" body with Some v -> v | None -> `Assoc [] in
  check (Json_util.string_default "sessionId" request "" = "s-1") "session";
  check (Json_util.string_default "mode" request "" = "queue") "mode";
  let out = Dsh_api.prompt_result ~session_id:"s-1" ~request_id:"r-1" (`Assoc [ ("accepted", `Bool true) ]) in
  check (Json_util.bool_default "accepted" out false) "accepted";
  check (Dsh_api.validate_prompt_args ~text:"hi" ~mode:"queue" = Ok ()) "valid";
  check (match Dsh_api.validate_prompt_args ~text:"" ~mode:"queue" with Error _ -> true | _ -> false) "missing text";
  check (match Dsh_api.validate_prompt_args ~text:"hi" ~mode:"bad" with Error _ -> true | _ -> false) "bad mode"

let () =
  List.iter (fun (name, f) -> try f (); print_endline ("ok - " ^ name) with e -> Printf.eprintf "FAIL - %s: %s\n" name (Printexc.to_string e); exit 1)
    [ ("dsh connect", test_connect); ("dsh rpc", test_rpc); ("dsh prompt", test_prompt) ]
