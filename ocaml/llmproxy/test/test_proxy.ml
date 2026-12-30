(* Tests for the llmproxy library against a local fake provider. *)

open Llmproxy

let failures = ref 0

let check name cond =
  if cond then Printf.printf "ok   %s\n%!" name
  else begin
    incr failures;
    Printf.printf "FAIL %s\n%!" name
  end

let tmpdir () =
  let d = Filename.temp_file "llmproxy-test-" "" in
  Sys.remove d;
  Unix.mkdir d 0o700;
  d

let rnd = lazy (Mirage_crypto_rng_unix.use_default ())

(* ---- fake provider ---------------------------------------------------- *)

let usage_json = `Assoc [
  ("prompt_tokens", `Int 1000); ("completion_tokens", `Int 500);
  ("total_tokens", `Int 1500);
  ("prompt_tokens_details", `Assoc [("cached_tokens", `Int 200)]) ]

let sse_body usage =
  String.concat "\n"
    [ "data: {\"choices\":[{\"delta\":{\"content\":\"hi\"}}],\"usage\":null}";
      "data: " ^ Yojson.Basic.to_string (`Assoc [("choices", `List []); ("usage", usage)]);
      "data: [DONE]";
      "" ]

(* The fake provider runs in a separate thread using a blocking socket
   server, so it can be shared with the Eio-based proxy tests. *)
let fake_server port_ref seen delay_ref reported_cost_ref =
  let sock = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
  Unix.setsockopt sock Unix.SO_REUSEADDR true;
  Unix.bind sock (Unix.ADDR_INET (Unix.inet_addr_loopback, 0));
  Unix.listen sock 16;
  let port = match Unix.getsockname sock with Unix.ADDR_INET (_, p) -> p | _ -> 0 in
  port_ref := port;
  let handle ic oc c =
    let rec read_headers acc =
      let line = input_line ic in
      if String.trim line = "" then List.rev acc else read_headers (line :: acc)
    in
    let hdrs = read_headers [] in
    let clen =
      List.find_map (fun l ->
          let l = String.lowercase_ascii l in
          if Util.starts_with ~prefix:"content-length:" l then
            Some (int_of_string (String.trim (String.sub l 15 (String.length l - 15))))
          else None) hdrs
    in
    let chunked = List.exists (fun l -> Util.starts_with ~prefix:"transfer-encoding: chunked" (String.lowercase_ascii l)) hdrs in
    let read_exact n =
      let b = Bytes.create n in
      really_input ic b 0 n;
      Bytes.to_string b
    in
    let body =
      if chunked then begin
        let buf = Buffer.create 256 in
        let rec loop () =
          let line = input_line ic in
          let line = if String.length line > 0 && line.[String.length line - 1] = '\r' then String.sub line 0 (String.length line - 1) else line in
          let size = int_of_string ("0x" ^ String.trim line) in
          if size = 0 then (ignore (input_line ic); ())
          else begin
            Buffer.add_string buf (read_exact size);
            ignore (input_line ic);
            loop ()
          end
        in
        loop ();
        Buffer.contents buf
      end else match clen with
      | Some n -> read_exact n
      | None -> ""
    in
    let auth = List.find_map (fun l ->
        let l = String.lowercase_ascii l in
        if Util.starts_with ~prefix:"authorization:" l then
          Some (String.trim (String.sub l 14 (String.length l - 14)))
        else None) hdrs in
    let method_ =
      match String.split_on_char ' ' (match hdrs with h :: _ -> h | [] -> "") with
      | m :: path :: _ -> (m, path)
      | _ -> ("", "")
    in
    seen := (fst method_, snd method_, auth, body) :: !seen;
    let send status ctype payload =
      let resp = Printf.sprintf "HTTP/1.1 %d OK\r\nContent-Type: %s\r\nContent-Length: %d\r\nConnection: close\r\n\r\n" status ctype (String.length payload) in
      if Sys.getenv_opt "TEST_DEBUG" <> None then Printf.eprintf "fake: %d %s len=%d\n%!" status ctype (String.length payload);
      output_string oc resp; output_string oc payload; flush oc;
      (try Unix.shutdown c Unix.SHUTDOWN_SEND with _ -> ())
    in
    match method_ with
    | ("GET", path) when Filename.check_suffix path "/models" ->
      send 200 "application/json"
        "{\"object\":\"list\",\"data\":[{\"id\":\"acme/one\",\"tiers\":[{\"tier\":\"private\",\"price\":{\"prompt_micros_per_mtok\":1000000,\"cached_prompt_micros_per_mtok\":100000,\"completion_micros_per_mtok\":3000000}}]},{\"id\":\"acme/two\"}]}"
    | ("POST", _) ->
      (match !delay_ref with Some d -> Unix.sleepf d | None -> ());
      let j = Yojson.Basic.from_string body in
      let usage : Yojson.Basic.t = match !reported_cost_ref with
        | Some c -> (match usage_json with
          | `Assoc kvs -> `Assoc (kvs @ [("cost", `Float c)])
          | v -> v)
        | None -> usage_json
      in
      let stream = Util.member_b "stream" j = Some true in
      if stream then send 200 "text/event-stream" (sse_body usage)
      else send 200 "application/json"
          (Yojson.Basic.to_string (`Assoc [("id", `String "cmpl-1"); ("usage", usage)]))
    | _ -> send 404 "application/json" "{}"
  in
  let _ =
    Thread.create (fun () ->
        while true do
          let c, _ = Unix.accept sock in
          let _ = Thread.create (fun () ->
              let ic = Unix.in_channel_of_descr c in
              let oc = Unix.out_channel_of_descr (Unix.dup c) in
              (try handle ic oc c with e -> if Sys.getenv_opt "TEST_DEBUG" <> None then Printf.eprintf "fake handler exn: %s\n%!" (Printexc.to_string e));
              (try close_in_noerr ic with _ -> ()); (try close_out_noerr oc with _ -> ());
              (try Unix.close c with _ -> ())) () in
          ()
        done) ()
  in
  ()

(* HTTP client for the proxy under test, using plain Unix sockets. *)
let http_call ~port ~method_ ~path ~headers ~body =
  if Sys.getenv_opt "TEST_DEBUG" <> None then Printf.eprintf "http_call %s %s port=%d\n%!" method_ path port;
  let sock = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
  Unix.connect sock (Unix.ADDR_INET (Unix.inet_addr_loopback, port));
  let oc = Unix.out_channel_of_descr sock in
  let ic = Unix.in_channel_of_descr (Unix.dup sock) in
  let req =
    Printf.sprintf "%s %s HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: %d\r\nConnection: close\r\n%s\r\n"
      method_ path (String.length body)
      (String.concat "" (List.map (fun (k, v) -> Printf.sprintf "%s: %s\r\n" k v) headers))
    ^ body
  in
  (try output_string oc req; flush oc with _ -> ());
  let status_line = try input_line ic with End_of_file | Sys_error _ -> "HTTP/1.1 000 Closed" in
  if Sys.getenv_opt "TEST_DEBUG" <> None then Printf.eprintf "client: %s\n%!" status_line;
  let rec read_hdr acc =
    match input_line ic with
    | exception (End_of_file | Sys_error _) -> List.rev acc
    | l -> if String.trim l = "" then List.rev acc else read_hdr (l :: acc)
  in
  let hdrs = read_hdr [] in
  let status = int_of_string (List.nth (String.split_on_char ' ' status_line) 1) in
  let body =
    if status = 204 || status = 304 then ""
    else if List.exists (fun l -> Util.starts_with ~prefix:"transfer-encoding: chunked" (String.lowercase_ascii l)) hdrs then begin
      let buf = Buffer.create 256 in
      let rec loop () =
        match input_line ic with
        | exception End_of_file -> ()
        | line ->
          let line = if String.length line > 0 && line.[String.length line - 1] = '\r' then String.sub line 0 (String.length line - 1) else line in
          let size = int_of_string ("0x" ^ String.trim line) in
          if size = 0 then () else begin
            Buffer.add_string buf (really_input_string ic size);
            ignore (input_line ic);
            loop ()
          end
      in
      loop ();
      Buffer.contents buf
    end else begin
      let cl = List.find_map (fun l ->
          let l = String.lowercase_ascii l in
          if Util.starts_with ~prefix:"content-length:" l then
            Some (int_of_string (String.trim (String.sub l 15 (String.length l - 15))))
          else None) hdrs in
      match cl with Some n -> really_input_string ic n | None -> ""
    end
  in
  (try close_in ic with _ -> ()); (try close_out oc with _ -> ());
  (status, body)

let err_code body =
  try match Util.member "error" (Yojson.Basic.from_string body) with
    | Some e -> (match Util.member_s "code" e with Some c -> c | None -> "?")
    | None -> "?"
  with _ -> "?"

let main () =
  Lazy.force rnd;
  let state = tmpdir () in
  let store = Store.create state in
  let port_ref = ref 0 in
  let seen = ref [] in
  let delay_ref = ref None in
  let reported_cost_ref = ref None in
  fake_server port_ref seen delay_ref reported_cost_ref;
  let up_port = !port_ref in
  (* register provider with discovery against the fake *)
  let p =
    Discover.discover ~base_url:(Printf.sprintf "http://127.0.0.1:%d/v1" up_port)
      ~api_key:"real-secret-key" ()
  in
  let prices = Discover.prices_from_models p in
  List.iter (fun (m, pr) -> Store.set_price store ~provider:"acme" ~model:m pr) prices;
  Store.save_providers store
    [ ("acme", { Store.name = "acme";
                 base_url = Printf.sprintf "http://127.0.0.1:%d/v1" up_port;
                 base_uri = Uri.of_string (Printf.sprintf "http://127.0.0.1:%d/v1" up_port);
                 api_key = "real-secret-key"; models_url = None;
                 models = List.map (fun m -> m.Discover.raw) p; pricing = prices;
                 models_refreshed_at = Some (Util.now_iso ()) }) ];
  (* discovery + pricing *)
  check "discovery finds two models" (List.length p = 2);
  check "discovery price input = 1e-6 USD/token"
    (match List.assoc_opt "acme/one" prices with Some pr -> abs_float (pr.Pricing.input -. 1e-6) < 1e-12 | None -> false);
  check "discovery price output = 3e-6"
    (match List.assoc_opt "acme/one" prices with Some pr -> abs_float (pr.Pricing.output -. 3e-6) < 1e-12 | None -> false);
  check "discovery price cached = 1e-7"
    (match List.assoc_opt "acme/one" prices with Some pr -> abs_float (pr.Pricing.cached_input -. 1e-7) < 1e-12 | None -> false);
  (* manual pricing overrides discovery *)
  Store.set_price store ~provider:"acme" ~model:"acme/two"
    { Pricing.input = 2e-6; output = 8e-6; cached_input = 2e-6; source = "manual" };
  check "manual price stored"
    (match Store.lookup_price store ~provider:"acme" ~model:"acme/two" with
     | Some pr -> abs_float (pr.output -. 8e-6) < 1e-12 | None -> false);
  (* key issuance *)
  let issue principal ?(max_tokens_per_hour = None) ?(max_cost_per_day = None)
      ?(max_concurrent_requests = None) () =
    let raw = "sk-cell-" ^ Util.url_safe_token 24 in
    let kid = "k-" ^ Util.random_hex 4 in
    let k : Store.key =
      { id = kid; principal; provider = Some "acme"; key_hash = Util.sha256_hex raw;
        created_at = Util.now_iso (); expires_at = None; max_tokens_per_hour;
        max_cost_per_day; max_concurrent_requests; revoked_at = None }
    in
    Store.save_keys store ((kid, k) :: Store.load_keys store);
    raw
  in
  (* start the proxy in a thread with its own Eio loop *)
  let proxy_port = ref 0 in
  let meter_ref = ref None in
  let start_proxy () =
    let ready = Condition.create () in
    let started = Mutex.create () in
    ignore (Thread.create (fun () ->
        Eio_main.run @@ fun env ->
        let net = Eio.Stdenv.net env in
        let client = Proxy.make_client net in
        let meter = Meter.create store in
        meter_ref := Some meter;
        Eio.Switch.run @@ fun sw ->
        let pool = Proxy.make_pool ~net ~sw in
        let clock = Eio.Stdenv.clock env in
        let next_event q t =
          try Some (Eio.Time.with_timeout_exn clock t (fun () -> Eio.Stream.take q))
          with Eio.Time.Timeout -> None
        in
        let cfg = { Proxy.store; meter; client; pool; next_event = Some next_event;
                    debug = Sys.getenv_opt "TEST_DEBUG" <> None } in
        let sock = Eio.Net.listen ~sw ~reuse_addr:true ~backlog:64 net
            (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)) in
        (match Eio.Net.listening_addr sock with
         | `Tcp (_, p) -> proxy_port := p; Mutex.lock started; Condition.signal ready; Mutex.unlock started
         | _ -> ());
        let server = Cohttp_eio.Server.make_response_action
            ~callback:(fun _conn req body -> Proxy.handle_action cfg req body) () in
        Cohttp_eio.Server.run ~on_error:(fun e -> if Sys.getenv_opt "TEST_DEBUG" <> None then Printf.eprintf "server on_error: %s\n%!" (Printexc.to_string e)) sock server) ());
    ignore started;
    Mutex.lock started;
    while !proxy_port = 0 do Condition.wait ready started done;
    Mutex.unlock started
  in
  start_proxy ();
  let pp = !proxy_port in
  let meter () = match !meter_ref with Some m -> m | None -> failwith "no meter" in
  (* pass-through + metering (stream) *)
  let key_a = issue "cell-a" () in
  seen := [];
  let st, body = http_call ~port:pp ~method_:"POST" ~path:"/v1/chat/completions"
      ~headers:[("Authorization", "Bearer " ^ key_a); ("Content-Type", "application/json")]
      ~body:{|{"model":"acme/one","stream":true,"messages":[{"role":"user","content":"x"}]}|} in
  check "stream status 200" (st = 200);
  check "stream body passthrough" (Util.starts_with ~prefix:"data: " body && String.length body > 20);
  check "upstream got real key" (match !seen with (_, _, Some a, _) :: _ -> String.lowercase_ascii a = "bearer real-secret-key" | _ -> false);
  check "upstream path" (match !seen with (_, p, _, _) :: _ -> p = "/v1/chat/completions" | _ -> false);
  check "upstream body intact" (match !seen with (_, _, _, b) :: _ -> String.length b = String.length {|{"model":"acme/one","stream":true,"messages":[{"role":"user","content":"x"}]}|} | _ -> false);
  let wait_for pred =
    let rec go n = if pred () || n = 0 then () else (Unix.sleepf 0.02; go (n - 1)) in go 100
  in
  wait_for (fun () -> List.length (Ledger.records (Store.ledger store)) >= 1);
  let last_usage () =
    List.find_opt (fun r -> Util.member_s "event" r = Some "usage") (List.rev (Ledger.records (Store.ledger store)))
  in
  (match last_usage () with
   | Some r ->
     check "usage total 1500" (Util.member_i "total_tokens" r = Some 1500);
     check "usage cost from table" (match Util.member_f "cost_usd" r with Some c -> abs_float (c -. 0.00232) < 1e-9 | None -> false);
     check "usage source table" (Util.member_s "cost_source" r = Some "table");
     (* our own split: 200 cached * 0.1 + 800 uncached * 1 + 500 * 3 per mtok *)
     check "cached cost 0.00002"
       (match Util.member_f "cached_input_cost_usd" r with Some c -> abs_float (c -. 0.00002) < 1e-12 | None -> false);
     check "new inference cost 0.0023"
       (match Util.member_f "new_inference_cost_usd" r with Some c -> abs_float (c -. 0.0023) < 1e-12 | None -> false);
     check "uncached input cost 0.0008"
       (match Util.member_f "uncached_input_cost_usd" r with Some c -> abs_float (c -. 0.0008) < 1e-12 | None -> false);
     check "completion cost 0.0015"
       (match Util.member_f "completion_cost_usd" r with Some c -> abs_float (c -. 0.0015) < 1e-12 | None -> false);
     check "computed cost = cached + new"
       (match Util.member_f "computed_cost_usd" r, Util.member_f "cached_input_cost_usd" r, Util.member_f "new_inference_cost_usd" r with
        | Some m, Some c, Some n -> abs_float (m -. (c +. n)) < 1e-12
        | _ -> false)
   | None -> check "usage record exists" false);
  (* non-stream + explicit provider prefix + query *)
  let st, body = http_call ~port:pp ~method_:"POST" ~path:"/p/acme/chat/completions?x=1"
      ~headers:[("Authorization", "Bearer " ^ key_a)] ~body:{|{"model":"acme/two"}|} in
  check "explicit provider status 200" (st = 200);
  check "query passed through" (match !seen with (_, p, _, _) :: _ -> p = "/v1/chat/completions?x=1" | _ -> false);
  check "non-stream usage total 1500"
    (match Yojson.Basic.from_string body with
     | j -> (match Util.member "usage" j with Some u -> Util.member_i "total_tokens" u = Some 1500 | None -> false)
     | exception _ -> false);
  (* upstream-reported cost wins *)
  reported_cost_ref := Some 0.0123;
  let cost_before = match last_usage () with Some r -> (match Util.member_f "cost_usd" r with Some c -> c | None -> 0.) | None -> 0. in
  ignore (http_call ~port:pp ~method_:"POST" ~path:"/v1/chat/completions"
            ~headers:[("Authorization", "Bearer " ^ key_a)] ~body:{|{"model":"acme/two"}|});
  wait_for (fun () -> match last_usage () with Some r -> Util.member_s "cost_source" r = Some "reported" | None -> false);
  let cost_after = match last_usage () with Some r -> (match Util.member_f "cost_usd" r with Some c -> c | None -> 0.) | None -> 0. in
  check "reported cost wins" (abs_float (cost_after -. 0.0123) < 1e-9);
  ignore cost_before;
  reported_cost_ref := None;
  (* auth errors *)
  let st, body = http_call ~port:pp ~method_:"POST" ~path:"/v1/chat/completions"
      ~headers:[("Authorization", "Bearer sk-cell-bogus")] ~body:"{}" in
  check "unknown key 401" (st = 401 && err_code body = "unknown_key");
  let st, body = http_call ~port:pp ~method_:"POST" ~path:"/v1/chat/completions" ~headers:[] ~body:"{}" in
  check "missing key 401" (st = 401 && err_code body = "missing_key");
  (* provider binding *)
  let key_b = issue "cell-b" () in
  let st, body = http_call ~port:pp ~method_:"POST" ~path:"/p/other/chat/completions"
      ~headers:[("Authorization", "Bearer " ^ key_b)] ~body:"{}" in
  check "unknown provider 404" (st = 404 && err_code body = "unknown_provider");
  Store.save_providers store
    ((fst (List.hd (Store.load_providers store)),
      { (snd (List.hd (Store.load_providers store))) with Store.base_url = "http://127.0.0.1:9/v1" }) :: []);
  let st, body = http_call ~port:pp ~method_:"POST" ~path:"/p/acme/chat/completions"
      ~headers:[("Authorization", "Bearer " ^ key_b)] ~body:"{}" in
  check "upstream unreachable 502" (st = 502 && err_code body = "upstream_error");
  (* restore provider *)
  Store.save_providers store
    [ ("acme", { Store.name = "acme";
                 base_url = Printf.sprintf "http://127.0.0.1:%d/v1" up_port;
                 base_uri = Uri.of_string (Printf.sprintf "http://127.0.0.1:%d/v1" up_port);
                 api_key = "real-secret-key"; models_url = None;
                 models = List.map (fun m -> m.Discover.raw) p; pricing = prices;
                 models_refreshed_at = Some (Util.now_iso ()) }) ];
  (* token quota *)
  let key_q = issue "cell-q" ~max_tokens_per_hour:(Some 2000) () in
  ignore (http_call ~port:pp ~method_:"POST" ~path:"/v1/chat/completions"
            ~headers:[("Authorization", "Bearer " ^ key_q)] ~body:{|{"model":"acme/one"}|});
  ignore (http_call ~port:pp ~method_:"POST" ~path:"/v1/chat/completions"
            ~headers:[("Authorization", "Bearer " ^ key_q)] ~body:{|{"model":"acme/one"}|});
  let st, body = http_call ~port:pp ~method_:"POST" ~path:"/v1/chat/completions"
      ~headers:[("Authorization", "Bearer " ^ key_q)] ~body:{|{"model":"acme/one"}|} in
  if Sys.getenv_opt "TEST_DEBUG" <> None then Printf.eprintf "quota3 st=%d body=%s\n%!" st body;
  check "token quota 429" (st = 429 && err_code body = "max_tokens_per_hour");
  (* cost quota: acme/two at 2/8 USD per Mtok => 0.006 per call; cap 0.01 *)
  let key_c = issue "cell-c" ~max_cost_per_day:(Some 0.01) () in
  ignore (http_call ~port:pp ~method_:"POST" ~path:"/v1/chat/completions"
            ~headers:[("Authorization", "Bearer " ^ key_c)] ~body:{|{"model":"acme/two"}|});
  ignore (http_call ~port:pp ~method_:"POST" ~path:"/v1/chat/completions"
            ~headers:[("Authorization", "Bearer " ^ key_c)] ~body:{|{"model":"acme/two"}|});
  let st, body = http_call ~port:pp ~method_:"POST" ~path:"/v1/chat/completions"
      ~headers:[("Authorization", "Bearer " ^ key_c)] ~body:{|{"model":"acme/two"}|} in
  check "cost quota 429" (st = 429 && err_code body = "max_cost_per_day");
  (* concurrency *)
  let key_r = issue "cell-r" ~max_concurrent_requests:(Some 1) () in
  delay_ref := Some 0.6;
  let result = ref None in
  let _ = Thread.create (fun () ->
      result := Some (http_call ~port:pp ~method_:"POST" ~path:"/v1/chat/completions"
                        ~headers:[("Authorization", "Bearer " ^ key_r)] ~body:{|{"model":"acme/one"}|})) () in
  wait_for (fun () -> Meter.inflight_of (meter ()) "cell-r" = 1);
  let st, body = http_call ~port:pp ~method_:"POST" ~path:"/v1/chat/completions"
      ~headers:[("Authorization", "Bearer " ^ key_r)] ~body:{|{"model":"acme/one"}|} in
  check "concurrency 429" (st = 429 && err_code body = "max_concurrent_requests");
  wait_for (fun () -> !result <> None);
  delay_ref := None;
  check "first concurrent call succeeds" (match !result with Some (200, _) -> true | _ -> false);
  (* revoke *)
  let raw = "sk-cell-revokeme" in
  let kid = "k-rev" in
  Store.save_keys store ((kid, { Store.id = kid; principal = "cell-v"; provider = Some "acme";
                                 key_hash = Util.sha256_hex raw; created_at = Util.now_iso ();
                                 expires_at = None; max_tokens_per_hour = None;
                                 max_cost_per_day = None; max_concurrent_requests = None;
                                 revoked_at = None }) :: Store.load_keys store);
  let st, _ = http_call ~port:pp ~method_:"POST" ~path:"/v1/chat/completions"
      ~headers:[("Authorization", "Bearer " ^ raw)] ~body:{|{"model":"acme/one"}|} in
  check "key works before revoke" (st = 200);
  Store.save_keys store
    ((kid, { (List.assoc kid (Store.load_keys store)) with revoked_at = Some (Util.now_iso ()) })
     :: List.remove_assoc kid (Store.load_keys store));
  let st, body = http_call ~port:pp ~method_:"POST" ~path:"/v1/chat/completions"
      ~headers:[("Authorization", "Bearer " ^ raw)] ~body:{|{"model":"acme/one"}|} in
  check "revoked key 401" (st = 401 && err_code body = "key_revoked");
  (* usage extraction: top-level cached_tokens fallback (OpenAI-compatible
     providers that report it outside prompt_tokens_details) *)
  let m2_store = Store.create (tmpdir ()) in
  let m2 = Meter.create m2_store in
  let k2 : Store.key = { id = "k-x"; principal = "cell-x"; provider = Some "acme";
                         key_hash = "h"; created_at = ""; expires_at = None;
                         max_tokens_per_hour = None; max_cost_per_day = None;
                         max_concurrent_requests = None; revoked_at = None } in
  let price : Pricing.price = { Pricing.input = 1e-6; output = 2e-6;
                                cached_input = 1e-7; source = "test" } in
  let usage_top : Yojson.Basic.t =
    `Assoc [("prompt_tokens", `Int 100); ("completion_tokens", `Int 10);
            ("total_tokens", `Int 110); ("cached_tokens", `Int 40)] in
  Meter.charge m2 ~key:k2 ~provider:"acme" ~model:"m" ~usage:(Some usage_top)
    ~price:(Some price) ~request_id:"r1" ~status:200 ~streamed:false ~disconnected:false ();
  (* charge enqueues asynchronously; wait for the flusher *)
  let rec wait_records n =
    if List.exists (fun r -> Util.member_s "event" r = Some "usage")
         (Ledger.records (Store.ledger m2_store)) || n = 0
    then () else (Unix.sleepf 0.01; wait_records (n - 1))
  in
  wait_records 200;
  let last =
    match List.find_opt (fun r -> Util.member_s "event" r = Some "usage")
            (List.rev (Ledger.records (Store.ledger m2_store))) with
    | Some r -> r
    | None -> `Assoc []
  in
  check "top-level cached_tokens recorded"
    (Util.member_i "cached_tokens" last = Some 40);
  check "top-level cached_tokens split out of uncached"
    (Util.member_i "uncached_input_tokens" last = Some 60);
  check "principal attributed on usage record"
    (Util.member_s "principal" last = Some "cell-x");
  (* ledger verify *)
  let ok, n, _, _, _ = Ledger.verify (Store.ledger store) in
  check (Printf.sprintf "ledger verifies (%d records)" n) (ok = `Ok);
  (* tamper detection *)
  let lp = Store.ledger_path store in
  let content = Util.read_file lp in
  let lines = String.split_on_char '\n' content in
  let tampered = List.map (fun l ->
      if Util.starts_with ~prefix:"{\"cost" l || String.length l > 20 then
        (* change a byte in the middle of a usage record *)
        (try
           let j = Yojson.Basic.from_string l in
           if Util.member_s "event" j = Some "usage" then
             Yojson.Basic.to_string (match j with
               | `Assoc kvs -> `Assoc (List.map (fun (k, v) -> if k = "total_tokens" then (k, `Int 999999) else (k, v)) kvs)
               | v -> v)
           else l
         with _ -> l)
      else l) lines in
  Util.write_json_atomic lp (`String "");  (* placeholder, overwritten below *)
  let oc = open_out_bin lp in output_string oc (String.concat "\n" tampered); close_out oc;
  let ok2, _, _, _, _ = Ledger.verify (Store.ledger store) in
  check "tampered ledger fails verification" (ok2 = `Bad);

  (* upstream connection reuse: two requests to the same provider should ride
     one keep-alive connection *)
  let ka_accepts = ref 0 in
  let ka_port = ref 0 in
  let ka_sock = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
  Unix.setsockopt ka_sock Unix.SO_REUSEADDR true;
  Unix.bind ka_sock (Unix.ADDR_INET (Unix.inet_addr_loopback, 0));
  Unix.listen ka_sock 16;
  (match Unix.getsockname ka_sock with Unix.ADDR_INET (_, p) -> ka_port := p | _ -> ());
  let ka_payload = "{\"id\":\"cmpl-ka\",\"usage\":{\"prompt_tokens\":1,\"completion_tokens\":1,\"total_tokens\":2}}" in
  ignore (Thread.create (fun () ->
      while true do
        let c, _ = Unix.accept ka_sock in
        incr ka_accepts;
        ignore (Thread.create (fun () ->
            let ic = Unix.in_channel_of_descr c in
            let oc = Unix.out_channel_of_descr (Unix.dup c) in
            (try
               while true do
                 let rec read_headers acc =
                   let line = input_line ic in
                   if String.trim line = "" then List.rev acc else read_headers (line :: acc)
                 in
                 let hdrs = read_headers [] in
                 let clen =
                   List.find_map (fun l ->
                       let l = String.lowercase_ascii l in
                       if Util.starts_with ~prefix:"content-length:" l then
                         Some (int_of_string (String.trim (String.sub l 15 (String.length l - 15))))
                       else None) hdrs
                 in
                 (match clen with
                  | Some n -> ignore (really_input_string ic n)
                  | None -> ());
                 output_string oc
                   (Printf.sprintf "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s"
                      (String.length ka_payload) ka_payload);
                 flush oc
               done
             with _ -> ());
            (try close_in_noerr ic with _ -> ());
            (try close_out_noerr oc with _ -> ());
            (try Unix.close c with _ -> ())) ())
      done) ());
  Store.save_providers store
    ((List.filter (fun (n, _) -> n <> "ka") (Store.load_providers store))
     @ [ ("ka", { Store.name = "ka"; base_url = Printf.sprintf "http://127.0.0.1:%d/v1" !ka_port;
                  base_uri = Uri.of_string (Printf.sprintf "http://127.0.0.1:%d/v1" !ka_port);
                  api_key = "ka-secret"; models_url = None; models = []; pricing = [];
                  models_refreshed_at = Some (Util.now_iso ()) }) ]);
  let key_ka_raw = "sk-cell-" ^ Util.url_safe_token 24 in
  let key_ka_id = "k-" ^ Util.random_hex 4 in
  Store.save_keys store
    ((key_ka_id, { Store.id = key_ka_id; principal = "cell-ka"; provider = Some "ka";
                   key_hash = Util.sha256_hex key_ka_raw; created_at = Util.now_iso ();
                   expires_at = None; max_tokens_per_hour = Some 100000; max_cost_per_day = None;
                   max_concurrent_requests = None; revoked_at = None })
     :: Store.load_keys store);
  let key_ka = key_ka_raw in
  let req_ka path =
    http_call ~port:pp ~method_:"POST" ~path
      ~headers:[("Authorization", "Bearer " ^ key_ka); ("Content-Type", "application/json")]
      ~body:{|{"model":"ka/m","messages":[{"role":"user","content":"x"}]}|}
  in
  ignore (req_ka "/p/ka/chat/completions");
  ignore (req_ka "/p/ka/chat/completions");
  let rec wait_accepts n =
    if !ka_accepts >= 1 || n = 0 then () else (Unix.sleepf 0.02; wait_accepts (n - 1))
  in
  wait_accepts 50;
  check (Printf.sprintf "two upstream requests reuse one connection (accepts=%d)" !ka_accepts) (!ka_accepts = 1);

  (* ---- unit-level regressions for the hot-path optimisations ---- *)
  (* top-level field scanner must agree with a full parse *)
  let raw_model body =
    match List.assoc_opt "model" (Util.top_level_raw_fields ["model"; "stream"] body) with
    | Some v -> (match Yojson.Basic.from_string v with `String m -> Some m | _ -> None | exception _ -> None)
    | None -> None
  in
  let full_model body =
    match Yojson.Basic.from_string body with
    | `Assoc _ as j -> Util.member_s "model" j
    | _ -> None
    | exception _ -> None
  in
  List.iter (fun body ->
      check (Printf.sprintf "scanner agrees with full parse: %s" (String.sub body 0 (min 40 (String.length body))))
        (raw_model body = full_model body))
    [ {|{"model":"a/b","stream":true,"messages":[{"role":"user","content":"hi"}]}|};
      {|{"messages":[{"content":"}{\"model\":\"wrong\""}],"model":"right","stream":false}|};
      {|{"model":"with \"quotes\" and \\ backslash","stream":true}|};
      {|{"nested":{"model":"inner"},"model":"outer"}|};
      {|{"a":[1,2,{"b":"c"}],"model":"m"}|};
      {|{"model": "spaced" , "stream" : true }|};
      {|{"stream":true}|};
      {|{}|} ];
  (* canonical JSON bytes are fixed (the ledger hash chain depends on them) *)
  check "canonical json bytes are stable"
    (Util.canonical_json (`Assoc [("b", `Int 1); ("a", `String "x\ty");
                                  ("c", `List [`Bool true; `Null; `Float 1.5])])
     = {|{"a":"x\ty","b":1,"c":[true,null,1.5]}|});
  (* Cross-implementation bytes: the hash of a record with these fields is
     fixed by the Python implementation (src/llmproxy.py content_hash). If
     this changes, ledgers written by either implementation stop verifying
     against the other. *)
  let py_fields =
    [ ("principal", `String "p"); ("cost_usd", `Float 0.5); ("total_tokens", `Int 10) ]
  in
  let py_body =
    `Assoc ([("seq", `Int 1); ("ts", `String "2026-01-01T00:00:00+0000");
             ("event", `String "usage")] @ py_fields
            @ [("prev_hash", `String (String.make 64 '0'))])
  in
  check "canonical json matches python implementation"
    (Util.sha256_hex (Util.canonical_json py_body)
     = "a6e32998051a2accefd0d1944e8cf4ec2adf404f645e9ffd607627d13faee3b0");
  (* summarize agrees with verify and totals the usage cost *)
  let sdir = tmpdir () in
  let sstore = Store.create sdir in
  let sledger = Store.ledger sstore in
  ignore (Ledger.append sledger "usage"
            [("principal", `String "p"); ("cost_usd", `Float 0.5);
             ("cached_input_cost_usd", `Float 0.1); ("new_inference_cost_usd", `Float 0.4);
             ("computed_cost_usd", `Float 0.5)]);
  ignore (Ledger.append sledger "usage"
            [("principal", `String "p"); ("cost_usd", `Float 0.25);
             ("cached_input_cost_usd", `Float 0.05); ("new_inference_cost_usd", `Float 0.2);
             ("computed_cost_usd", `Float 0.25)]);
  let sum = Ledger.summarize sledger in
  let ok, n, _, _, _ = Ledger.verify sledger in
  check "summarize agrees with verify" (sum.Ledger.verdict = ok && sum.records = n && n = 2);
  check "summarize totals usage cost"
    (abs_float (sum.Ledger.cost_usd -. 0.75) < 1e-9
     && abs_float (sum.Ledger.cached_cost_usd -. 0.15) < 1e-9
     && abs_float (sum.Ledger.new_inference_cost_usd -. 0.6) < 1e-9);
  (* the per-domain key index must see a changed keys file *)
  let kdir = tmpdir () in
  let kstore = Store.create kdir in
  let mk id hash = { Store.id; principal = "p"; provider = None; key_hash = hash;
                     created_at = Util.now_iso (); expires_at = None;
                     max_tokens_per_hour = None; max_cost_per_day = None;
                     max_concurrent_requests = None; revoked_at = None } in
  Store.save_keys kstore [("k1", mk "k1" "hash-one")];
  check "key index finds issued key" (Store.find_key_by_hash kstore "hash-one" <> None);
  Store.save_keys kstore [("k1", mk "k1" "hash-one"); ("k2", mk "k2" "hash-two")];
  check "key index sees newly added key" (Store.find_key_by_hash kstore "hash-two" <> None);
  check "key index does not return stale key" (Store.find_key_by_hash kstore "hash-gone" = None);

  (* SSE: a charge publishes its usage record to every subscriber, and
     unsubscribing stops delivery. *)
  let sdir = tmpdir () in
  let sstore = Store.create sdir in
  let smeter = Meter.create sstore in
  let (sid, sq) = Meter.subscribe smeter in
  let sk : Store.key = { id = "k-sse"; principal = "cell-sse"; provider = Some "acme";
                         key_hash = "h"; created_at = ""; expires_at = None;
                         max_tokens_per_hour = None; max_cost_per_day = None;
                         max_concurrent_requests = None; revoked_at = None } in
  let susage : Yojson.Basic.t =
    `Assoc [("prompt_tokens", `Int 11); ("completion_tokens", `Int 7);
            ("total_tokens", `Int 18)] in
  Meter.charge smeter ~key:sk ~provider:"acme" ~model:"m-sse"
    ~usage:(Some susage) ~price:None ~request_id:"r-sse" ~status:200
    ~streamed:false ~disconnected:false ();
  let ev = Eio.Stream.take_nonblocking sq in
  check "charge publishes a usage event to subscribers"
    (match ev with
     | Some e -> Util.member_s "model" e = Some "m-sse"
                 && Util.member_i "total_tokens" e = Some 18
     | None -> false);
  Meter.unsubscribe smeter sid;
  Meter.charge smeter ~key:sk ~provider:"acme" ~model:"m-sse2"
    ~usage:(Some susage) ~price:None ~request_id:"r-sse2" ~status:200
    ~streamed:false ~disconnected:false ();
  check "unsubscribed stream receives no further events"
    (Eio.Stream.take_nonblocking sq = None);

  (* --host parsing: dotted-quad -> raw bytes, invalid rejected *)
  (let open Llmproxy in
   let ok =
     Proxy.ipv4_of_string "10.200.0.1" = Eio.Net.Ipaddr.of_raw
       (String.init 4 (function 0 -> '\010' | 1 -> '\200' | 2 -> '\000' | _ -> '\001'))
   in
   check "--host ipv4 parses to the right raw bytes" ok;
   let bad =
     try ignore (Proxy.ipv4_of_string "999.1.1.1"); false
     with Failure _ -> true
   in
   check "--host rejects an out-of-range ipv4" bad;
   let bad2 =
     try ignore (Proxy.ipv4_of_string "not-an-ip"); false
     with Failure _ -> true
   in
   check "--host rejects a non-ipv4 string" bad2);

  Printf.printf "\n%d failure(s)\n%!" !failures;
  if !failures > 0 then exit 1

let () = main ()
