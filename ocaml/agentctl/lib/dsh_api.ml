(** Pure wire contracts for the cell DSH web API.

This module deliberately does not perform HTTP. It owns the JSON shapes,
redirect/cookie handling rules, RPC request construction, and response
validation so the host transport can be implemented independently.
*)

type http_response = {
  status : int;
  headers : (string * string) list;
  body : string;
}

type rpc_result = {
  value : Yojson.Safe.t;
}

let lower_headers headers =
  List.map (fun (k, v) -> (String.lowercase_ascii k, v)) headers

let header name response =
  let name = String.lowercase_ascii name in
  List.assoc_opt name (lower_headers response.headers)

let connect_path token =
  "/connect?token=" ^ Uri.pct_encode ~component:`Query_value token ^ "&interactions=none"

let connect_cookie response =
  if response.status <> 200 && response.status <> 302 then
    Error (Printf.sprintf "/connect returned %d: %s" response.status (String.sub response.body 0 (min 200 (String.length response.body))))
  else
    match header "set-cookie" response with
    | None -> Error "/connect returned no Set-Cookie"
    | Some cookie -> Ok (match String.index_opt cookie ';' with Some i -> String.sub cookie 0 i | None -> cookie)

let rpc_id ~rng () = "rpc-" ^ rng 8

let rpc_body ~rpc_id ~endpoint ~args : Yojson.Safe.t =
  `Assoc
    [
      ("type", `String "client-request");
      ("rpcId", `String rpc_id);
      ("method", `String endpoint);
      ("payload", `Assoc [ ("args", args) ]);
    ]

let rpc_path endpoint = "/api/" ^ endpoint

let parse_rpc_response ~endpoint ~rpc_id (response : http_response) : (rpc_result, string) result =
  if response.status <> 200 then
    Error (Printf.sprintf "%s HTTP %d: %s" endpoint response.status (String.sub response.body 0 (min 200 (String.length response.body))))
  else
    match Yojson.Safe.from_string response.body with
    | exception Yojson.Json_error _ ->
        Error (Printf.sprintf "%s non-JSON response: %s" endpoint (String.sub response.body 0 (min 200 (String.length response.body))))
    | (`Assoc f as env) ->
        if Json_util.string_default "type" env "" <> "server-response" then
          Error (Printf.sprintf "%s bad envelope: %s" endpoint (String.sub response.body 0 (min 200 (String.length response.body))))
        else if Json_util.string_default "rpcId" env "" <> rpc_id then
          Error (Printf.sprintf "%s rpcId mismatch" endpoint)
        else
          (match List.assoc_opt "result" f with
          | Some (`Assoc result) when Json_util.bool_default "ok" (`Assoc result) false ->
              Ok { value = (match List.assoc_opt "value" result with Some v -> v | None -> `Assoc []) }
          | Some (`Assoc result) ->
              let err = match List.assoc_opt "error" result with Some (`Assoc e) -> `Assoc e | _ -> `Assoc [] in
              Error (Printf.sprintf "%s failed: %s: %s" endpoint (Json_util.string_default "code" err "") (Json_util.string_default "message" err ""))
          | _ -> Error (Printf.sprintf "%s failed: missing result" endpoint))
    | _ -> Error (Printf.sprintf "%s bad envelope: %s" endpoint (String.sub response.body 0 (min 200 (String.length response.body))))

let ensure_session_request ~workspace : Yojson.Safe.t =
  `Assoc [ ("request", `Assoc [ ("cwd", `String workspace) ]) ]

let session_id_from_value value =
  match Json_util.string_opt "sessionId" value with
  | Some s when s <> "" -> Ok s
  | _ -> Error "session/create returned no sessionId"

let prompt_request ~request_id ~session_id ~mode ~text : Yojson.Safe.t =
  `Assoc
    [
      ("request",
        `Assoc
          [
            ("requestId", `String request_id);
            ("sessionId", `String session_id);
            ("mode", `String mode);
            ("content", `List [ `Assoc [ ("type", `String "text"); ("text", `String text) ] ]);
          ]);
    ]

let prompt_result ~session_id ~request_id value : Yojson.Safe.t =
  `Assoc
    [
      ("accepted", `Bool (Json_util.bool_default "accepted" value false));
      ("session_id", `String session_id);
      ("request_id", `String request_id);
    ]

let dsh_prompt_args = [ "--text"; "--session"; "--mode" ]

let validate_prompt_args ~text ~mode =
  if String.trim text = "" then Error (Json_util.error "prompt_missing" "cell dsh prompt needs --text <prompt>")
  else if mode <> "queue" && mode <> "steer" then
    Error (Json_util.error "bad_mode" "mode must be queue|steer")
  else Ok ()
