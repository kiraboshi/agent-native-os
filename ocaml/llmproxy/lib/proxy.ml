(* The HTTP proxy server: auth, provider routing, quota checks, transparent
   pass-through (request and response bytes unmodified) and usage metering. *)


type config = {
  store : Store.t;
  meter : Meter.t;
  client : Cohttp_eio.Client.t;
  debug : bool;
}

let body_to_string (b : Cohttp_eio__.Body.t) : string =
  let (Eio.Resource.T (b, ops)) = b in
  let (module X) = Eio.Resource.get ops Eio.Flow.Pi.Source in
  match List.find_map (function Cohttp_eio.Body.String get -> Some (get b) | _ -> None) X.read_methods with
  | Some s -> s
  | None ->
    let buf = Buffer.create 4096 in
    let chunk = Cstruct.create 65536 in
    let rec go () =
      match X.single_read b chunk with
      | n -> Buffer.add_string buf (Cstruct.to_string (Cstruct.sub chunk 0 n)); go ()
      | exception End_of_file -> ()
    in
    go ();
    Buffer.contents buf

let hop_by_hop =
  [ "connection"; "keep-alive"; "proxy-authenticate"; "proxy-authorization";
    "te"; "trailers"; "transfer-encoding"; "upgrade"; "host"; "content-length" ]

let make_client net =
  Mirage_crypto_rng_unix.use_default ();
  let auth = match Ca_certs.authenticator () with
    | Ok a -> a
    | Error (`Msg m) -> failwith ("CA certs: " ^ m)
  in
  let https uri flow =
    let host = match Uri.host uri with Some h -> h | None -> failwith "no host" in
    let config = match Tls.Config.client ~authenticator:auth () with
      | Ok c -> c | Error (`Msg m) -> failwith ("tls config: " ^ m)
    in
    let dn =
      match Domain_name.of_string host with
      | Ok d -> (match Domain_name.host d with Ok h -> Some h | Error _ -> None)
      | Error _ -> None
    in
    Tls_eio.client_of_flow config ?host:dn flow
  in
  Cohttp_eio.Client.make ~https:(Some https) net

(* ---- JSON responses --------------------------------------------------- *)

let json_body j = Yojson.Basic.to_string j

let respond_json ~status j =
  Cohttp_eio.Server.respond ~status ~body:(Eio.Flow.string_source (json_body j)) ()

let refuse ~status ~reason ~message =
  respond_json ~status
    (`Assoc [("error", `Assoc [("message", `String message); ("type", `String "proxy_error");
                                ("code", `String reason)])])

(* ---- routing ---------------------------------------------------------- *)

let split_path p = List.filter (fun s -> s <> "") (String.split_on_char '/' p)

(* /p/<provider>/<rest> selects the provider explicitly and strips the
   prefix; any other path is passed through to the key's bound provider (or
   the only registered one). *)
let route path =
  match split_path path with
  | "p" :: provider :: rest when rest <> [] -> Some (provider, "/" ^ String.concat "/" rest)
  | _ -> None

let join_url (base : Uri.t) (upstream_path : string) (query : string) =
  let bpath = match Uri.path base with "/" -> "" | p -> p in
  let bpath =
    if String.length bpath > 0 && bpath.[String.length bpath - 1] = '/' then
      String.sub bpath 0 (String.length bpath - 1)
    else bpath
  in
  let is_prefixed =
    bpath <> "" && (upstream_path = bpath || Util.starts_with ~prefix:(bpath ^ "/") upstream_path)
  in
  let up_path = if is_prefixed then upstream_path else bpath ^ upstream_path in
  let up_path = if up_path = "" then "/" else up_path in
  let uri = Uri.with_path base up_path in
  if query = "" then uri else Uri.with_query uri (Uri.query_of_encoded query)

(* ---- auth ------------------------------------------------------------- *)

let authenticate cfg (headers : Http.Header.t) =
  let token =
    match Http.Header.get headers "authorization" with
    | Some a when Util.starts_with ~prefix:"bearer " (String.lowercase_ascii a) ->
      String.trim (String.sub a 7 (String.length a - 7))
    | _ ->
      (match Http.Header.get headers "x-api-key" with Some k -> String.trim k | None -> "")
  in
  if token = "" then Error "missing_key"
  else
    let h = Util.sha256_hex token in
    match Store.find_key_by_hash cfg.store h with
    | None -> Error "unknown_key"
    | Some (_, k) -> if k.revoked_at <> None then Error "key_revoked" else Ok k

(* ---- SSE / JSON usage extraction -------------------------------------- *)

let usage_from_sse (body : string) : Yojson.Basic.t option =
  let last = ref None in
  String.split_on_char '\n' body
  |> List.iter (fun line ->
      if Util.starts_with ~prefix:"data:" line then begin
        let payload = String.trim (String.sub line 5 (String.length line - 5)) in
        if payload <> "" && payload <> "[DONE]" then
          match Yojson.Basic.from_string payload with
          | `Assoc _ as j ->
            (match Util.member "usage" j with Some (`Assoc _ as u) -> last := Some u | _ -> ())
          | _ -> ()
          | exception _ -> ()
      end);
  !last

let usage_from_json (body : string) : Yojson.Basic.t option =
  match Yojson.Basic.from_string body with
  | `Assoc _ as j -> (match Util.member "usage" j with Some (`Assoc _ as u) -> Some u | _ -> None)
  | _ -> None
  | exception _ -> None

(* ---- the handler ------------------------------------------------------ *)

(* [writer] is cohttp-eio's per-request writer (the connection's request
   and output buffer); a response closure writes itself through it. *)
let handle cfg ~(writer : Cohttp_eio.Server.writer) (req : Http.Request.t)
    (body : Cohttp_eio__.Body.t) =
  let open Cohttp in
  let respond (r : Cohttp_eio.Server.response) = r writer in
  let headers = Request.headers req in
  let meth = Request.meth req in
  let path = Uri.path (Request.uri req) in
  let query = Uri.query (Request.uri req) |> Uri.encoded_of_query in
  let reply status j = respond (respond_json ~status j) in
  let deny status ~reason ~message = respond (refuse ~status ~reason ~message) in
  if meth = `GET && path = "/health" then
    let v = Ledger.verify (Store.ledger cfg.store) in
    let ok, n, _, _, _ = v in
    (* Cumulative split of cost: cached prefix vs. new inference. *)
    let cached_cost = ref 0. and new_cost = ref 0. and computed = ref 0. and cost = ref 0. in
    List.iter
      (fun r ->
         if Util.member_s "event" r = Some "usage" then begin
           let f k = match Util.member_f k r with Some x -> x | None -> 0. in
           cached_cost := !cached_cost +. f "cached_input_cost_usd";
           new_cost := !new_cost +. f "new_inference_cost_usd";
           computed := !computed +. f "computed_cost_usd";
           cost := !cost +. f "cost_usd"
         end)
      (Ledger.records (Store.ledger cfg.store));
    reply `OK
      (`Assoc
         [ ("ok", `Bool true);
           ("version", `String "0.2.0");
           ("ledger", `Assoc [("ok", `Bool (ok = `Ok)); ("records", `Int n)]);
           ("providers", `List (List.map (fun (n, _) -> `String n) (Store.load_providers cfg.store)));
           ("cost", `Assoc
                      [ ("total_usd", `Float !cost);
                        ("cached_input_usd", `Float !cached_cost);
                        ("new_inference_usd", `Float !new_cost);
                        ("computed_usd", `Float !computed) ]) ])
  else
    match authenticate cfg headers with
    | Error err ->
      deny `Unauthorized ~reason:err ~message:("proxy authentication failed: " ^ err)
    | Ok key ->
      let provs = Store.load_providers cfg.store in
      let explicit, provider, rest =
        match route path with Some (p, r) -> (true, p, r) | None -> (false, "", path)
      in
      let provider =
        if explicit then Some provider
        else
          match key.provider with
          | Some bound when List.mem_assoc bound provs -> Some bound
          | _ -> (match provs with [(n, _)] -> Some n | _ -> None)
      in
      match provider with
      | None ->
        deny `Not_found ~reason:"unknown_provider"
          ~message:"no provider selected; use /p/<provider>/... or bind the key to one"
      | Some provider ->
        match List.assoc_opt provider provs with
         | None ->
           deny `Not_found ~reason:"unknown_provider"
             ~message:(Printf.sprintf "provider %S is not registered" provider)
         | Some p ->
           match key.provider with
            | Some b when b <> provider ->
              deny `Forbidden ~reason:"provider_not_allowed"
                ~message:(Printf.sprintf "key is bound to provider %S" b)
            | _ ->
              let upstream_path = if explicit then rest else path in
              let body_str = body_to_string body in
              if String.length body_str > 64 * 1024 * 1024 then
                deny `Request_entity_too_large ~reason:"body_too_large"
                  ~message:"request body too large"
              else
                match Meter.check cfg.meter key with
                 | Some reason ->
                   Meter.deny cfg.meter ~principal:key.principal ~provider ~reason
                     ~path:upstream_path;
                   deny `Too_many_requests ~reason ~message:("quota exceeded: " ^ reason)
                 | None ->
                   let model, streamed =
                     match Yojson.Basic.from_string body_str with
                     | `Assoc _ as j ->
                       ((match Util.member_s "model" j with Some m -> m | None -> ""),
                        (match Util.member_b "stream" j with Some b -> b | None -> false))
                     | _ -> ("", false)
                     | exception _ -> ("", false)
                   in
                   let base = Uri.of_string p.base_url in
                   let target = join_url base upstream_path query in
                   let req_id = Util.random_hex 8 in
                   Meter.enter cfg.meter key.principal;
                   Fun.protect
                     ~finally:(fun () -> Meter.leave cfg.meter key.principal)
                     (fun () ->
                        let out_headers =
                          Http.Header.fold
                            (fun k v h ->
                               let lk = String.lowercase_ascii k in
                               if List.mem lk hop_by_hop || lk = "authorization" then h
                               else Http.Header.add h k v)
                            headers (Http.Header.init ())
                          |> fun h -> Http.Header.add h "authorization" ("Bearer " ^ p.api_key)
                          |> fun h -> Http.Header.add h "host" (Uri.host_with_default target)
                          |> fun h -> Http.Header.add h "user-agent" "agent-native-os-llmproxy/0.2.0"
                          |> fun h -> Http.Header.add h "x-proxy-request-id" req_id
                        in
                        let out_body : Cohttp_eio__.Body.t option =
                          if body_str = "" then None else Some (Eio.Flow.string_source body_str)
                        in
                        match
                          Eio.Switch.run (fun sw ->
                              let resp, resp_body =
                                match out_body with
                                | None ->
                                  Cohttp_eio.Client.call cfg.client ~sw ~headers:out_headers meth
                                    target
                                | Some _ ->
                                  Cohttp_eio.Client.call cfg.client ~sw ~headers:out_headers ~chunked:false meth
                                    target ~body:(Eio.Flow.string_source body_str)
                              in
                              (resp, body_to_string resp_body))
                        with
                        | exception e ->
                          if cfg.debug then prerr_endline ("upstream error: " ^ Printexc.to_string e);
                          ignore
                            (Meter.log cfg.meter "upstream_error"
                               [ ("principal", `String key.principal);
                                 ("provider", `String provider);
                                 ("request_id", `String req_id);
                                 ("error", `String (Printexc.to_string e)) ]);
                          deny `Bad_gateway ~reason:"upstream_error"
                            ~message:("upstream request failed: " ^ Printexc.to_string e)
                        | (resp, full) ->
                          let status = Response.status resp in
                          let ctype =
                            match Response.headers resp |> fun h -> Http.Header.get h "content-type" with
                            | Some c -> String.lowercase_ascii c
                            | None -> ""
                          in
                          let is_sse =
                            Util.starts_with ~prefix:"text/event-stream" ctype || streamed
                          in
                          let resp_headers =
                            Http.Header.fold
                              (fun k v h ->
                                 if List.mem (String.lowercase_ascii k) hop_by_hop then h
                                 else Http.Header.add h k v)
                              (Response.headers resp) (Http.Header.init ())
                            |> fun h -> Http.Header.add h "x-proxy-request-id" req_id
                          in
                          (* Read the upstream body to completion, then respond with
                             a fixed-length body. [Server.respond] returns once the
                             body has been written, so the copy is complete for
                             usage extraction before we charge the ledger. *)
                          let full = if String.length full > 64 * 1024 * 1024 then String.sub full 0 (64 * 1024 * 1024) else full in
                          respond
                            (Cohttp_eio.Server.respond_string ~status ~headers:resp_headers
                               ~body:full ());
                          let price = Store.lookup_price cfg.store ~provider ~model in
                          let usage =
                            if is_sse then usage_from_sse full else usage_from_json full
                          in
                          Meter.charge cfg.meter ~key ~provider ~model ~usage ~price
                            ~request_id:req_id ~status:(Code.code_of_status status)
                            ~streamed:is_sse ~disconnected:false)

(* Run the proxy server. Blocks forever (until the process is signalled).
   With [workers] > 1, N Eio domains each accept connections on their own
   SO_REUSEPORT listener bound to the same address. The store, meter and
   ledger writer are shared and thread-safe; each domain gets its own HTTP
   client. *)
let run cfg ~env ~host ~port ?(workers = 1) () =
  ignore host;
  let workers = max 1 workers in
  let net = Eio.Stdenv.net env in
  let domain_mgr = Eio.Stdenv.domain_mgr env in
  let serve_domain () =
    Eio.Switch.run @@ fun sw ->
    let socket =
      Eio.Net.listen ~sw ~reuse_addr:true ~reuse_port:(workers > 1) ~backlog:256 net
        (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
    in
    let client = make_client net in
    let cfg = { cfg with client } in
    let server =
      Cohttp_eio.Server.make
        ~callback:(fun _conn req body writer -> handle cfg ~writer req body)
        ()
    in
    Cohttp_eio.Server.run ~on_error:(fun e ->
        if cfg.debug then prerr_endline ("proxy connection error: " ^ Printexc.to_string e))
      socket server
  in
  if workers = 1 then serve_domain ()
  else begin
    (* Domain_manager.run blocks the calling fiber until that domain
       finishes, so fork one fiber per worker and wait for all of them.
       The last worker runs in this domain. *)
    Eio.Switch.run @@ fun sw ->
    let done_ = ref 0 in
    let mu = Mutex.create () in
    let cv = Condition.create () in
    let mark () =
      Mutex.lock mu; incr done_; Condition.broadcast cv; Mutex.unlock mu
    in
    for _ = 1 to workers do
      Eio.Fiber.fork ~sw (fun () ->
          Fun.protect ~finally:mark (fun () ->
              Eio.Domain_manager.run domain_mgr serve_domain))
    done;
    Mutex.lock mu;
    while !done_ < workers do ignore (Condition.wait cv mu) done;
    Mutex.unlock mu
  end
