(* llmproxy CLI: provider registry, model discovery, cost table, keys,
   usage, ledger verification and the proxy server. *)

open Cmdliner
open Llmproxy

let version = "0.2.0"

let default_state () =
  match Sys.getenv_opt "LLMPROXY_STATE" with
  | Some s -> s
  | None -> "/var/lib/agent-native-os/llmproxy"

let state_t =
  Arg.(value & opt string (default_state ()) & info ["state"] ~docv:"DIR"
         ~doc:"Controller-owned state directory (default \\$LLMPROXY_STATE or /var/lib/agent-native-os/llmproxy).")

let print_json j = print_endline (Yojson.Basic.pretty_to_string j)

let fail fmt = Printf.ksprintf (fun s -> prerr_endline s; exit 1) fmt

(* ---- provider commands ------------------------------------------------ *)

let discover_into (store : Store.t) (p : Store.provider) =
  let models =
    Discover.discover ~base_url:p.base_url ~api_key:p.api_key ?models_url:p.models_url ()
  in
  let prices = Discover.prices_from_models models in
  let p = { p with models = List.map (fun m -> m.Discover.raw) models;
                   pricing = prices;
                   models_refreshed_at = Some (Util.now_iso ()) } in
  List.iter (fun (m, pr) -> Store.set_price store ~provider:p.name ~model:m pr) prices;
  p

let provider_add store name base_url api_key_env api_key_file models_url discover force =
  let provs = Store.load_providers store in
  if List.mem_assoc name provs && not force then fail "provider %s exists (use --force)" name;
  let api_key =
    match api_key_env with
    | Some env -> (match Sys.getenv_opt env with Some v when v <> "" -> v | _ -> "")
    | None -> (match api_key_file with Some f -> String.trim (Util.read_file f) | None -> "")
  in
  if api_key = "" then fail "no api key for %s: set the env var or pass --api-key-file" name;
  let base_url = String.trim base_url in
  let p = { Store.name; base_url; base_uri = Uri.of_string base_url; api_key;
            models_url; models = []; pricing = []; models_refreshed_at = None } in
  let p =
    if discover || models_url <> None then
      try discover_into store p
      with e -> if discover then fail "model discovery failed: %s" (Printexc.to_string e) else p
    else p
  in
  Store.save_providers store ((name, p) :: List.remove_assoc name provs);
  ignore (Ledger.append (Store.ledger store) "provider.added"
            [("provider", `String name); ("base_url", `String p.base_url);
             ("models", `Int (List.length p.models))]);
  print_json (`Assoc [("ok", `Bool true); ("provider", `String name);
                      ("models", `Int (List.length p.models))])

let provider_cmd action name state =
  let store = Store.create state in
  match action with
  | "list" ->
    print_json
      (`Assoc
         [ ("providers",
            `List
              (List.map
                 (fun (n, (p : Store.provider)) ->
                    `Assoc [("name", `String n); ("base_url", `String p.base_url);
                            ("models", `Int (List.length p.models))])
                 (Store.load_providers store))) ])
  | "show" ->
    (match name with
     | Some n ->
       (match Store.find_provider store n with
        | None -> fail "no such provider: %s" n
        | Some p ->
          let j = Store.provider_to_json p in
          let j = match j with
            | `Assoc kvs -> `Assoc (List.map (fun (k, v) -> if k = "api_key" then (k, `String "***") else (k, v)) kvs)
            | v -> v
          in
          print_json j)
     | None -> fail "provider show needs a name")
  | "remove" ->
    (match name with
     | Some n ->
       if not (List.mem_assoc n (Store.load_providers store)) then fail "no such provider: %s" n;
       Store.save_providers store (List.remove_assoc n (Store.load_providers store));
       ignore (Ledger.append (Store.ledger store) "provider.removed" [("provider", `String n)])
     | None -> fail "provider remove needs a name")
  | "refresh" ->
    (match name with
     | Some n ->
       (match Store.find_provider store n with
        | None -> fail "no such provider: %s" n
        | Some p ->
          (try
             let p = discover_into store p in
             Store.save_providers store ((n, p) :: List.remove_assoc n (Store.load_providers store));
             ignore (Ledger.append (Store.ledger store) "provider.refreshed"
                       [("provider", `String n); ("models", `Int (List.length p.models))]);
             print_json (`Assoc [("ok", `Bool true); ("models", `Int (List.length p.models))])
           with e -> fail "model discovery failed: %s" (Printexc.to_string e)))
     | None -> fail "provider refresh needs a name")
  | _ -> fail "unknown provider action"

(* ---- pricing ---------------------------------------------------------- *)

let pricing_set store provider model input output cached_input currency unit =
  let mk p =
    let f = Pricing.per_token ~unit ~currency in
    { Pricing.input = f p; output = f output;
      cached_input = f (match cached_input with Some c -> c | None -> input);
      source = "manual" }
  in
  let price = mk input in
  Store.set_price store ~provider ~model price;
  ignore (Ledger.append (Store.ledger store) "pricing.set"
            [("provider", `String provider); ("model", `String model);
             ("input", `Float price.input); ("output", `Float price.output)]);
  print_json (`Assoc [("ok", `Bool true); ("model", `String model); ("price", Pricing.to_json price)])

let pricing_import store provider file =
  let j = Yojson.Basic.from_file file in
  let table =
    match j with
    | `List l -> List.map (fun e -> (Util.member_s "id" e, e)) l
    | `Assoc _ ->
      (match Util.member "models" j with
       | Some (`List l) -> List.map (fun e -> (Util.member_s "id" e, e)) l
       | Some (`Assoc kvs) -> List.map (fun (m, v) -> (Some m, v)) kvs
       | _ -> List.map (fun (m, v) -> (Some m, v)) (match j with `Assoc kvs -> kvs | _ -> []))
    | _ -> []
  in
  let n = ref 0 in
  List.iter
    (fun (m, v) ->
       match m with
       | None -> ()
       | Some m ->
         (match Util.member_f "input" v, Util.member_f "output" v with
          | Some i, Some o ->
            let unit = match Util.member_s "unit" v with Some u -> u | None -> "mtok" in
            let cur = match Util.member_s "currency" v with Some c -> c | None -> "USD" in
            let f = Pricing.per_token ~unit ~currency:cur in
            let cached = match Util.member_f "cached_input" v with Some c -> c | None -> i in
            Store.set_price store ~provider ~model:m
              { Pricing.input = f i; output = f o; cached_input = f cached; source = "import" };
            incr n
          | _ -> ()))
    table;
  ignore (Ledger.append (Store.ledger store) "pricing.imported"
            [("provider", `String provider); ("models", `Int !n)]);
  print_json (`Assoc [("ok", `Bool true); ("imported", `Int !n)])

let pricing_list store provider =
  let ps = Store.load_pricing store in
  let ps = match provider with Some p -> List.filter (fun (n, _) -> n = p) ps | None -> ps in
  print_json
    (`Assoc
       [ ("providers",
          `Assoc
            (List.map
               (fun (prov, models) ->
                  (prov, `Assoc [("models", `Assoc (List.map (fun (m, p) -> (m, Pricing.to_json p)) models))]))
               ps)) ])

(* ---- keys ------------------------------------------------------------- *)

let key_issue store principal provider max_tokens_per_hour max_cost_per_day
    max_concurrent_requests expires =
  let keys = Store.load_keys store in
  let raw = "sk-cell-" ^ Util.url_safe_token 24 in
  let kid = "k-" ^ Util.random_hex 4 in
  let expires_at =
    match expires with Some e -> Some (Unix.time () +. Util.parse_duration e) | None -> None
  in
  let k : Store.key =
    { id = kid; principal; provider; key_hash = Util.sha256_hex raw;
      created_at = Util.now_iso (); expires_at; max_tokens_per_hour; max_cost_per_day;
      max_concurrent_requests; revoked_at = None }
  in
  Store.save_keys store ((kid, k) :: keys);
  ignore (Ledger.append (Store.ledger store) "key.issued"
            [("key_id", `String kid); ("principal", `String principal)]);
  print_json (`Assoc [("ok", `Bool true); ("id", `String kid); ("key", `String raw);
                      ("principal", `String principal)])

let key_list store =
  print_json
    (`Assoc
       [ ("keys",
          `List
            (List.map
               (fun (_, k) ->
                  let j = Store.key_to_json k in
                  match j with
                  | `Assoc kvs -> `Assoc (List.filter (fun (n, _) -> n <> "key_hash") kvs)
                  | v -> v)
               (Store.load_keys store))) ])

let key_revoke store id =
  let keys = Store.load_keys store in
  match List.assoc_opt id keys with
  | None -> fail "no such key: %s" id
  | Some k ->
    Store.save_keys store ((id, { k with revoked_at = Some (Util.now_iso ()) }) :: List.remove_assoc id keys);
    ignore (Ledger.append (Store.ledger store) "key.revoked"
              [("key_id", `String id); ("principal", `String k.principal)])

(* ---- usage / ledger / doctor ------------------------------------------ *)

let usage store principal since =
  let since_s = match since with Some s -> Util.parse_duration s | None -> 86400. in
  let since_t = Unix.time () -. since_s in
  (* requests, prompt, completion, total, cost, unpriced, cached tokens,
     cached cost, new inference cost, computed cost *)
  let tbl : (string, int * int * int * int * float * int * int * float * float * float) Hashtbl.t =
    Hashtbl.create 8
  in
  List.iter
    (fun rec_ ->
       if Util.member_s "event" rec_ = Some "usage" then
         let ts = match Util.member_f "ts_epoch" rec_ with Some t -> t | None -> 0. in
         if ts >= since_t then
           let p = match Util.member_s "principal" rec_ with Some p -> p | None -> "?" in
           if principal = None || principal = Some p then
             let pt = match Util.member_i "prompt_tokens" rec_ with Some i -> i | None -> 0 in
             let ct = match Util.member_i "completion_tokens" rec_ with Some i -> i | None -> 0 in
             let tt = match Util.member_i "total_tokens" rec_ with Some i -> i | None -> 0 in
             let cached = match Util.member_i "cached_tokens" rec_ with Some i -> i | None -> 0 in
             let cost = match Util.member_f "cost_usd" rec_ with Some f -> f | None -> 0. in
             let priced = Util.member_b "priced" rec_ = Some true in
             let cached_cost = match Util.member_f "cached_input_cost_usd" rec_ with Some f -> f | None -> 0. in
             let new_cost = match Util.member_f "new_inference_cost_usd" rec_ with Some f -> f | None -> 0. in
             let computed = match Util.member_f "computed_cost_usd" rec_ with Some f -> f | None -> 0. in
             let (r, a, b, c, d, u, ck, cc, nc, mc) =
               match Hashtbl.find_opt tbl p with
               | Some x -> x
               | None -> (0, 0, 0, 0, 0., 0, 0, 0., 0., 0.)
             in
             Hashtbl.replace tbl p
               (r + 1, a + pt, b + ct, c + tt, d +. cost,
                u + (if priced || tt = 0 then 0 else 1),
                ck + cached, cc +. cached_cost, nc +. new_cost, mc +. computed))
    (Ledger.records (Store.ledger store));
  let usage_j =
    `Assoc
      (Hashtbl.fold
         (fun p (r, a, b, c, d, u, ck, cc, nc, mc) acc ->
            (p, `Assoc
                   [ ("requests", `Int r); ("prompt_tokens", `Int a);
                     ("completion_tokens", `Int b); ("total_tokens", `Int c);
                     ("cached_tokens", `Int ck);
                     ("cost_usd", `Float d);
                     ("cached_input_cost_usd", `Float cc);
                     ("new_inference_cost_usd", `Float nc);
                     ("computed_cost_usd", `Float mc);
                     ("unpriced", `Int u) ]) :: acc)
         tbl [])
  in
  print_json (`Assoc [("since", `String (match since with Some s -> s | None -> "24h")); ("usage", usage_j)])

let ledger_verify store =
  let v = Ledger.verify (Store.ledger store) in
  let rc = ref 0 in
  let ok, n, head, bad_seq, reason = v in
  print_json
    (`Assoc
       ([("ok", `Bool (ok = `Ok)); ("records", `Int n); ("head_hash", `String head)]
        @ (match bad_seq with Some s -> [("first_bad_seq", `Int s)] | None -> [])
        @ (match reason with Some r -> [("reason", `String r)] | None -> [])));
  if ok <> `Ok then rc := 1;
  !rc

(* ---- serve ------------------------------------------------------------ *)

let serve store host port workers =
  ignore host;
  let cfg_store = Store.create store in
  let meter = Meter.create cfg_store in
  let run () =
    Eio_main.run @@ fun env ->
    let net = Eio.Stdenv.net env in
    let client = Proxy.make_client net in
    Eio.Switch.run @@ fun sw ->
    let pool = Proxy.make_pool ~net ~sw in
    let clock = Eio.Stdenv.clock env in
    let next_event q t =
      try Some (Eio.Time.with_timeout_exn clock t (fun () -> Eio.Stream.take q))
      with Eio.Time.Timeout -> None
    in
    let cfg : Proxy.config =
      { store = cfg_store; meter; client; pool;
        next_event = Some next_event;
        debug = Sys.getenv_opt "LLMPROXY_DEBUG" <> None }
    in
    Meter.log meter "proxy.started"
      [("host", `String host); ("port", `Int port); ("version", `String version)];
    Printf.printf "llmproxy listening on http://%s:%d (workers=%d)\n%!" host port workers;
    Fun.protect
      ~finally:(fun () ->
        Meter.log meter "proxy.stopped" [];
        Ledger.Writer.sync meter.writer)
      (fun () -> Proxy.run cfg ~env ~host ~port ~workers ())
  in
  run ()

(* ---- Cmdliner wiring -------------------------------------------------- *)

let state = Term.(const (fun s -> s) $ state_t)

let cmd_serve =
  let doc = "Run the proxy server." in
  let host = Arg.(value & opt string "127.0.0.1" & info ["host"]) in
  let port = Arg.(value & opt int 18080 & info ["port"]) in
  let workers =
    Arg.(value & opt int (max 1 (min 8 (Domain.recommended_domain_count ()))) & info ["workers"])
  in
  let t = Term.(const (fun state host port workers -> serve state host port workers) $ state $ host $ port $ workers) in
  Cmd.v (Cmd.info "serve" ~doc) t

let cmd_provider =
  let doc = "Manage providers." in
  let action = Arg.(required & pos 0 (some string) None & info [] ~docv:"ACTION") in
  let name = Arg.(value & pos 1 (some string) None & info [] ~docv:"NAME") in
  let base_url = Arg.(value & opt string "" & info ["base-url"]) in
  let api_key_env = Arg.(value & opt (some string) None & info ["api-key-env"]) in
  let api_key_file = Arg.(value & opt (some string) None & info ["api-key-file"]) in
  let models_url = Arg.(value & opt (some string) None & info ["models-url"]) in
  let discover = Arg.(value & flag & info ["discover"]) in
  let force = Arg.(value & flag & info ["force"]) in
  let t =
    Term.(const (fun state action name base_url api_key_env api_key_file models_url discover force ->
            if action = "add" then
              match name with
              | Some name -> provider_add (Store.create state) name base_url api_key_env api_key_file models_url discover force
              | None -> fail "provider add needs a name"
            else provider_cmd action name state)
          $ state $ action $ name $ base_url $ api_key_env $ api_key_file $ models_url $ discover $ force)
  in
  Cmd.v (Cmd.info "provider" ~doc) t

let cmd_pricing =
  let doc = "Manage the cost table (USD per token internally)." in
  let action = Arg.(required & pos 0 (some string) None & info [] ~docv:"ACTION") in
  let a1 = Arg.(value & pos 1 (some string) None & info [] ~docv:"PROVIDER") in
  let a2 = Arg.(value & pos 2 (some string) None & info [] ~docv:"MODEL_OR_FILE") in
  let input = Arg.(value & opt (some float) None & info ["input"]) in
  let output = Arg.(value & opt (some float) None & info ["output"]) in
  let cached_input = Arg.(value & opt (some float) None & info ["cached-input"]) in
  let currency = Arg.(value & opt string "USD" & info ["currency"]) in
  let unit = Arg.(value & opt string "mtok" & info ["unit"]) in
  let provider = Arg.(value & opt (some string) None & info ["provider"]) in
  let t =
    Term.(const (fun state action a1 a2 input output cached_input currency unit provider ->
            let store = Store.create state in
            match action, a1, a2 with
            | "set", Some prov, Some model ->
              (match input, output with
               | Some i, Some o -> pricing_set store prov model i o cached_input currency unit
               | _ -> fail "pricing set needs --input and --output")
            | "import", Some prov, Some file -> pricing_import store prov file
            | "list", prov, _ -> pricing_list store (match prov with Some _ -> prov | None -> provider)
            | _ -> fail "usage: pricing set PROVIDER MODEL --input P --output P | pricing import PROVIDER FILE | pricing list [--provider P]")
          $ state $ action $ a1 $ a2 $ input $ output $ cached_input $ currency $ unit $ provider)
  in
  Cmd.v (Cmd.info "pricing" ~doc) t

let cmd_key =
  let doc = "Manage proxy keys (sk-cell-...)." in
  let action = Arg.(required & pos 0 (some string) None & info [] ~docv:"ACTION") in
  let principal = Arg.(value & opt (some string) None & info ["principal"]) in
  let provider = Arg.(value & opt (some string) None & info ["provider"]) in
  let mth = Arg.(value & opt (some int) None & info ["max-tokens-per-hour"]) in
  let mcd = Arg.(value & opt (some float) None & info ["max-cost-per-day"]) in
  let mcr = Arg.(value & opt (some int) None & info ["max-concurrent-requests"]) in
  let expires = Arg.(value & opt (some string) None & info ["expires"]) in
  let id = Arg.(value & pos 1 (some string) None & info [] ~docv:"KEY_ID") in
  let t =
    Term.(const (fun state action principal provider mth mcd mcr expires id ->
            let store = Store.create state in
            match action with
            | "issue" -> (match principal with Some p -> key_issue store p provider mth mcd mcr expires | None -> fail "key issue needs --principal")
            | "list" -> key_list store
            | "revoke" -> (match id with Some i -> key_revoke store i | None -> fail "key revoke needs a key id")
            | _ -> fail "usage: key issue --principal ID | key list | key revoke ID")
          $ state $ action $ principal $ provider $ mth $ mcd $ mcr $ expires $ id)
  in
  Cmd.v (Cmd.info "key" ~doc) t

let cmd_usage =
  let doc = "Sum token usage and cost over a window." in
  let principal = Arg.(value & opt (some string) None & info ["principal"]) in
  let since = Arg.(value & opt (some string) None & info ["since"] ~docv:"DURATION") in
  let t = Term.(const (fun state principal since -> usage (Store.create state) principal since) $ state $ principal $ since) in
  Cmd.v (Cmd.info "usage" ~doc) t

let cmd_ledger =
  let doc = "Verify the hash-chained ledger." in
  let t = Term.(const (fun state -> ignore (ledger_verify (Store.create state))) $ state) in
  Cmd.v (Cmd.info "ledger" ~doc) t

let cmd_doctor =
  let doc = "Check the state directory and ledger." in
  let t =
    Term.(const (fun state ->
            let store = Store.create state in
            let ok, n, _, _, _ = Ledger.verify (Store.ledger store) in
            print_json
              (`Assoc
                 [ ("ok", `Bool (ok = `Ok));
                   ("state", `String state);
                   ("providers", `List (List.map (fun (n, _) -> `String n) (Store.load_providers store)));
                   ("ledger", `Assoc [("ok", `Bool (ok = `Ok)); ("records", `Int n)]) ]))
          $ state)
  in
  Cmd.v (Cmd.info "doctor" ~doc) t

let () =
  let info = Cmd.info "llmproxy" ~version ~doc:"In-house transparent LLM gateway." in
  Cmd.eval (Cmd.group info [cmd_serve; cmd_provider; cmd_pricing; cmd_key; cmd_usage; cmd_ledger; cmd_doctor])
  |> exit
