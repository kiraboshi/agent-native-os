(** Pure DSH HTTP/connect contract helpers.

    These mirror the request/response shapes in the Python controller's
    [_dsh_http], [_dsh_connect] and [_dsh_rpc] helpers. They do not perform
    any HTTP request; runtime execution remains in Python until the runtime
    cutover slice. *)

type response = { status : int; headers : (string * string) list; body : string }

let default_timeout = 10.0
let rpc_timeout = 30.0
let probe_timeout_extra = 5.0
let connect_ok_statuses = [ 200; 302 ]
let error_body_limit = 200
let loopback_host = "127.0.0.1"

let http_url ~port ~path = Printf.sprintf "http://%s:%d%s" loopback_host port path

let lower_headers headers =
  List.map (fun (k, v) -> (String.lowercase_ascii k, v)) headers

let find_header headers name =
  let lname = String.lowercase_ascii name in
  let rec loop = function
    | [] -> None
    | (k, v) :: rest -> if String.lowercase_ascii k = lname then Some v else loop rest
  in
  loop headers

let connect_path ~token =
  Printf.sprintf "/connect?token=%s&interactions=none" token

let no_launch_token_error =
  "no DSH launch token (is the cell DSH running? see run/dsh.log)"

let no_set_cookie_error = "/connect returned no Set-Cookie"

let connect_error ~code ~body =
  let n = min error_body_limit (String.length body) in
  Printf.sprintf "/connect returned %d: %s" code (String.sub body 0 n)

let cookie_value header =
  match String.index_opt header ';' with
  | Some i -> String.sub header 0 i
  | None -> header

let connect_cookie headers =
  match find_header headers "set-cookie" with
  | Some v -> Ok (cookie_value v)
  | None -> Error no_set_cookie_error

let decode_body body =
  (* UTF-8 decoding with replacement is the Python contract; OCaml strings
     are byte sequences, so this is the identity at the contract level. *)
  body

let status_ok code = List.mem code connect_ok_statuses

let rpc_id ~bytes = bytes
let rpc_body ~rpc_id ~method_ ~args =
  `Assoc
    [
      ("type", `String "client-request");
      ("rpcId", `String rpc_id);
      ("method", `String method_);
      ("payload", `Assoc [ ("args", args) ]);
    ]

let rpc_envelope_type = "server-response"

let rpc_result ~rpc_id envelope =
  match envelope with
  | `Assoc fields ->
      let get k = List.assoc_opt k fields in
      (match get "type" with
       | Some (`String t) when t = rpc_envelope_type -> (
           match get "rpcId" with
           | Some (`String id) when id = rpc_id -> (
               match get "result" with
               | Some (`Assoc result_fields) -> (
                   match List.assoc_opt "ok" result_fields with
                   | Some (`Bool true) ->
                       Ok (Option.value (List.assoc_opt "value" result_fields) ~default:`Null)
                   | _ ->
                       let err =
                         match List.assoc_opt "error" result_fields with
                         | Some (`Assoc e) ->
                             let code =
                               match List.assoc_opt "code" e with
                               | Some (`String s) -> s
                               | _ -> ""
                             in
                             let message =
                               match List.assoc_opt "message" e with
                               | Some (`String s) -> s
                               | _ -> ""
                             in
                             Printf.sprintf "%s: %s" code message
                         | _ -> "unknown error"
                       in
                       Error err)
               | _ -> Error "missing result")
           | _ -> Error "rpcId mismatch")
       | _ -> Error "bad envelope")
  | _ -> Error "bad envelope"

let rpc_http_error ~endpoint ~status ~body =
  let n = min error_body_limit (String.length body) in
  Printf.sprintf "%s HTTP %d: %s" endpoint status (String.sub body 0 n)

let rpc_non_json_error ~endpoint ~body =
  let n = min error_body_limit (String.length body) in
  Printf.sprintf "%s non-JSON response: %s" endpoint (String.sub body 0 n)

let rpc_bad_envelope_error ~endpoint ~body =
  let n = min error_body_limit (String.length body) in
  Printf.sprintf "%s bad envelope: %s" endpoint (String.sub body 0 n)

let rpc_failed_error ~endpoint ~code ~message =
  Printf.sprintf "%s failed: %s: %s" endpoint code message
