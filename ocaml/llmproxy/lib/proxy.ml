(* The HTTP proxy server: auth, provider routing, quota checks, transparent
   pass-through (request and response bytes unmodified) and usage metering. *)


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

(* ---- upstream connection pool --------------------------------------- *)

(* cohttp-eio's Client.call opens a fresh socket for every request and closes
   it when the request's switch ends, so each completion pays a TCP (and TLS)
   handshake. [Pool] keeps idle connections keyed by (scheme, host, port) and
   hands them back to later requests in the same worker domain.

   Connections are attached to the server's switch (they outlive individual
   requests). A connection is returned to the pool only when its response was
   read to completion and the peer did not ask to close it; otherwise it is
   closed. Idle connections expire after [idle_ttl] seconds and each key keeps
   at most [max_idle_per_key] of them. *)

module Pool = struct
  type conn = {
    key : string * string * int;
    flow : [ Eio.Flow.two_way_ty | Eio.Resource.close_ty ] Eio.Std.r;
    mutable last_used : float;
  }

  type flow = [ Eio.Flow.two_way_ty | Eio.Resource.close_ty ] Eio.Std.r

  type t = {
    connect_raw : sw:Eio.Switch.t -> Uri.t -> flow;
    sw : Eio.Switch.t;
    idle : (string * string * int, conn list) Hashtbl.t;
    max_idle_per_key : int;
    idle_ttl : float;
  }

  let now () = Unix.gettimeofday ()

  let key_of uri =
    ( Option.value ~default:"http" (Uri.scheme uri),
      Uri.host_with_default ~default:"localhost" uri,
      match Uri.port uri with
      | Some p -> p
      | None -> if Uri.scheme uri = Some "https" then 443 else 80 )

  let create ~connect_raw ~sw =
    { connect_raw; sw; idle = Hashtbl.create 8;
      max_idle_per_key = 16; idle_ttl = 30.0 }

  let close_conn (c : conn) =
    (try Eio.Flow.close c.flow with _ -> ())

  (* Drop expired connections. Called on the pool's own domain (cooperative),
     so no lock is needed. *)
  let prune (p : t) (k : string * string * int) : conn list =
    let t = now () in
    let kept =
      List.filter
        (fun c ->
           if t -. c.last_used > p.idle_ttl then begin
             close_conn c; false
           end else true)
        (Option.value ~default:[] (Hashtbl.find_opt p.idle k))
    in
    if kept = [] then Hashtbl.remove p.idle k else Hashtbl.replace p.idle k kept;
    kept

  let connect (p : t) uri : conn =
    let flow = p.connect_raw ~sw:p.sw uri in
    { key = key_of uri; flow; last_used = now () }

  (* Returns the connection and whether it came from the idle pool. *)
  let acquire (p : t) uri : conn * bool =
    let k = key_of uri in
    match prune p k with
    | c :: rest -> if rest = [] then Hashtbl.remove p.idle k else Hashtbl.replace p.idle k rest; (c, true)
    | [] -> (connect p uri, false)

  let release (p : t) (c : conn) ~reusable =
    if reusable then begin
      c.last_used <- now ();
      let cs = c :: prune p c.key in
      let cs =
        if List.length cs > p.max_idle_per_key then begin
          (match List.rev cs with
           | last :: _ -> close_conn last
           | [] -> ());
          List.filteri (fun i _ -> i < p.max_idle_per_key) cs
        end else cs
      in
      if cs = [] then Hashtbl.remove p.idle c.key else Hashtbl.replace p.idle c.key cs
    end else
      close_conn c

  let discard (_p : t) (c : conn) = close_conn c

  (* One HTTP request/response exchange over an existing connection. Mirrors
     cohttp-eio's Client.call_on_socket (which is not exported): write the
     request, read the response headers, return the response and its body
     reader. The caller must drain the body before the connection is reused. *)
  let exchange ~sw ?headers ?body ~meth uri (c : conn) =
    let body_length =
      match body with
      | None -> Some 0L
      | Some (Eio.Resource.T (body, ops)) ->
        let module X = (val Eio.Resource.get ops Eio.Flow.Pi.Source) in
        List.find_map
          (function
            | Cohttp_eio.Body.String m -> Some (String.length (m body) |> Int64.of_int)
            | _ -> None)
          X.read_methods
    in
    let request =
      Cohttp.Request.make_for_client ?headers
        ~chunked:(Option.is_none body_length)
        ?body_length meth uri
    in
    Eio.Buf_write.with_flow c.flow @@ fun output ->
    Eio.Fiber.fork ~sw (fun () ->
        Cohttp_eio__.Io.Request.write ~flush:false
          (fun writer ->
             match body with
             | None -> ()
             | Some body -> Cohttp_eio__.Utils.flow_to_writer body writer Cohttp_eio__.Io.Request.write_body)
          request output);
    let input = Eio.Buf_read.of_flow ~max_size:max_int c.flow in
    match Cohttp_eio__.Io.Response.read input with
    | `Eof -> failwith "connection closed by peer"
    | `Invalid reason -> failwith reason
    | `Ok response ->
      (match Cohttp.Response.has_body response with
       | `No -> (response, `Body None)
       | `Yes | `Unknown ->
         let reader = Cohttp_eio__.Io.Response.make_body_reader response input in
         (response, `Body (Some reader)))

  let reusable (response : Cohttp.Response.t) =
    match Http.Header.get (Cohttp.Response.headers response) "connection" with
    | Some v -> String.lowercase_ascii (String.trim v) <> "close"
    | None -> true

  (* Read the rest of the body (if any) into a string. *)
  let drain_body (body : [ `Body of _ option ]) =
    match body with
    | `Body None -> ""
    | `Body (Some reader) ->
      let buf = Buffer.create 4096 in
      let rec loop () =
        match Cohttp_eio__.Io.Response.read_body_chunk reader with
        | Cohttp.Transfer.Done -> ()
        | Chunk s | Final_chunk s -> Buffer.add_string buf s; loop ()
      in
      loop ();
      Buffer.contents buf
end

type config = {
  store : Store.t;
  meter : Meter.t;
  client : Cohttp_eio.Client.t;
  pool : Pool.t;
  debug : bool;
  (* Takes the next SSE event, or returns [None] after [t] seconds. The Eio
     clock belongs to the domain serving the connection, so it is captured
     in a closure when that domain builds its config. *)
  next_event : (Yojson.Basic.t Eio.Stream.t -> float -> Yojson.Basic.t option) option;
}

(* Perform one upstream request, reusing a pooled connection when possible.
   A pooled connection may have been closed by the peer while idle; if the
   first attempt fails on a reused connection we discard it and retry once on
   a fresh connection. The response body is read fully before the connection
   is returned to the pool. *)
let pool_call (pool : Pool.t) ~sw ~headers ~meth ~target ~body =
  let attempt c =
    match Pool.exchange ~sw ~headers ?body ~meth target c with
    | (resp, body) ->
      let full = Pool.drain_body body in
      Pool.release pool c ~reusable:(Pool.reusable resp);
      (resp, full)
    | exception e ->
      Pool.discard pool c;
      raise e
  in
  let c, reused = Pool.acquire pool target in
  match attempt c with
  | ok -> ok
  | exception e ->
    if not reused then raise e
    else
      (* A pooled connection may have been closed by the peer while idle;
         retry once on a fresh connection. *)
      attempt (Pool.connect pool target)

(* TLS client wrapper shared by the cohttp client and the connection pool. *)
let make_https () =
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
  https

(* Build a pool whose connections are attached to [sw] and close with it. *)
let make_pool ~net ~sw =
  let https = make_https () in
  let connect_raw ~sw uri =
    let scheme = Uri.scheme uri in
    let host = Uri.host_with_default ~default:"localhost" uri in
    let service =
      match Uri.port uri with
      | Some port -> string_of_int port
      | None -> Option.value ~default:"http" scheme
    in
    let addr =
      match Eio.Net.getaddrinfo_stream ~service net host with
      | ip :: _ -> ip
      | [] -> failwith ("cannot resolve " ^ host)
    in
    let raw = Eio.Net.connect ~sw net addr in
    match scheme with
    | Some "https" -> (https uri raw :> Pool.flow)
    | _ -> (raw :> Pool.flow)
  in
  Pool.create ~connect_raw ~sw

let make_client net =
  let https = make_https () in
  Cohttp_eio.Client.make ~https:(Some https) net

(* ---- JSON responses --------------------------------------------------- *)

let json_body j = Yojson.Basic.to_string j

let respond_json ~status j =
  Cohttp_eio.Server.respond ~status ~body:(Eio.Flow.string_source (json_body j)) ()

let refuse ~status ~reason ~message =
  respond_json ~status
    (`Assoc [("error", `Assoc [("message", `String message); ("type", `String "proxy_error");
                                ("code", `String reason)])])


let respond_html ~status body =
  Cohttp_eio.Server.respond ~status ~headers:(Http.Header.of_list [("content-type", "text/html; charset=utf-8")])
    ~body:(Eio.Flow.string_source body) ()

(* ---- dashboard UI (GET /ui, GET /ui/api/summary) ------------------------ *)

let ui_html_path =
  (* src/llmproxy_ui.html lives beside the Python module; the OCaml binary is
     built from ocaml/llmproxy, so look for the file relative to the repo
     root or an explicit LLMPROXY_UI_HTML override. *)
  lazy
    (match Sys.getenv_opt "LLMPROXY_UI_HTML" with
     | Some p -> p
     | None ->
       let candidates = [
         Filename.concat (Sys.getcwd ()) "src/llmproxy_ui.html";
         Filename.concat (Sys.getcwd ()) "../../src/llmproxy_ui.html";
         Filename.concat (Sys.getcwd ()) "../../../src/llmproxy_ui.html";
       ] in
       match List.find_opt Sys.file_exists candidates with
       | Some p -> p
       | None -> "src/llmproxy_ui.html")

let ui_html () =
  let path = Lazy.force ui_html_path in
  let ic = open_in_bin path in
  Fun.protect ~finally:(fun () -> close_in_noerr ic) (fun () ->
      really_input_string ic (in_channel_length ic))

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
        (* Most SSE chunks are token deltas with no usage object; skip the
           JSON parse entirely unless the chunk can carry one. *)
        if payload <> "" && payload <> "[DONE]" && Util.contains_substring ~needle:"\"usage\"" payload then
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

(* /health verifies the hash chain and sums usage costs, which is a full
   parse + re-hash of the ledger (~11us per record). Cache the result keyed on
   the ledger file's (mtime, size) so a scrape does not re-read the whole
   file every time it is unchanged. *)
let health_mutex = Mutex.create ()
let health_cache : (string, float * int * Ledger.summary) Hashtbl.t = Hashtbl.create 2

let health_summary cfg =
  let path = Store.ledger_path cfg.store in
  let stamp = Store.file_stamp path in
  Mutex.lock health_mutex;
  let cached =
    match Hashtbl.find_opt health_cache path with
    | Some (mtime, size, s) when (mtime, size) = stamp -> Some s
    | _ -> None
  in
  Mutex.unlock health_mutex;
  match cached with
  | Some s -> s
  | None ->
    let s = Ledger.summarize (Store.ledger cfg.store) in
    Mutex.lock health_mutex;
    Hashtbl.replace health_cache path (fst stamp, snd stamp, s);
    Mutex.unlock health_mutex;
    s

let ui_summary cfg ~window ?(filters = []) ?(group_by = "model")
    ?bucket_s () =
  let since_s = match window with Some w -> Util.parse_duration w | None -> 86400. in
  let since_t = Unix.time () -. since_s in
  let providers =
    List.map
      (fun (name, p) ->
         let models =
           List.map
             (fun m ->
                let id = match Util.member_s "id" m with Some i -> i | None -> "" in
                let price = List.assoc_opt id p.Store.pricing in
                `Assoc
                  [ ("id", `String id);
                    ("context_length", (match Util.member_i "context_length" m with Some i -> `Int i | None -> `Null));
                    ("max_output_tokens", (match Util.member_i "max_output_tokens" m with Some i -> `Int i | None -> `Null));
                    ("input", (match price with Some pr -> `Float pr.Pricing.input | None -> `Null));
                    ("output", (match price with Some pr -> `Float pr.Pricing.output | None -> `Null)) ])
             p.Store.models
         in
         `Assoc
           [ ("name", `String name);
             ("base_url", `String p.Store.base_url);
             ("refreshed_at", (match p.Store.models_refreshed_at with Some t -> `String t | None -> `Null));
             ("models", `List models) ])
      (Store.load_providers cfg.store)
  in
  let keys =
    List.map
      (fun (_kid, k) ->
         `Assoc
           [ ("id", `String k.Store.id);
             ("principal", `String k.Store.principal);
             ("provider", (match k.Store.provider with Some p -> `String p | None -> `Null));
             ("created_at", `String k.Store.created_at);
             ("expires_at", (match k.Store.expires_at with Some f -> `Float f | None -> `Null));
             ("max_tokens_per_hour", (match k.Store.max_tokens_per_hour with Some i -> `Int i | None -> `Null));
             ("max_cost_per_day", (match k.Store.max_cost_per_day with Some f -> `Float f | None -> `Null));
             ("revoked_at", (match k.Store.revoked_at with Some t -> `String t | None -> `Null)) ])
      (Store.load_keys cfg.store)
  in
  (* per-principal usage totals over the window *)
  let tbl : (string, int * int * int * int * float * int * int * float * float * float) Hashtbl.t =
    Hashtbl.create 8
  in
  let recent = ref [] in
  let buckets_n = ref 60 in
  let bucket_s =
    match bucket_s with
    | Some b when b > 0.0 ->
      buckets_n := max 1 (int_of_float (since_s /. b) + 1);
      b
    | _ ->
      (* "auto": 5s buckets for short windows (a live view), 60 equal slices
         for long ones so the payload stays bounded. *)
      let b = if since_s <= 3600.0 then 5.0
              else max 1.0 (since_s /. float_of_int !buckets_n) in
      buckets_n := max 1 (int_of_float (since_s /. b) + 1);
      b
  in
  let buckets_n = !buckets_n in
  let series : (float * int * int * int * float) array =
    Array.init buckets_n (fun i -> (since_t +. float_of_int i *. bucket_s, 0, 0, 0, 0.0))
  in
  (* bucket index -> group value -> (completion, prompt, total, requests, duration_s) *)
  let bucket_models : (int, (string, int * int * int * int * float) Hashtbl.t) Hashtbl.t =
    Hashtbl.create 16
  in
  let bucket_groups : (int, (string, int * int * int * int * float) Hashtbl.t) Hashtbl.t =
    Hashtbl.create 16
  in
  let facet_seen : (string, unit) Hashtbl.t = Hashtbl.create 32 in
  let tot_comp = ref 0 and tot_prompt = ref 0 and tot_total = ref 0 and tot_req = ref 0 in
  let tot_dur = ref 0.0 and dur_known = ref 0 in
  List.iter
    (fun rec_ ->
       if Util.member_s "event" rec_ = Some "usage" then begin
         let passes =
           List.for_all
             (fun (k, v) -> Util.member_s k rec_ = Some v)
             filters
         in
         let ts = match Util.member_f "ts_epoch" rec_ with Some t -> t | None -> 0. in
         if passes && ts >= since_t then begin
           let p = match Util.member_s "principal" rec_ with Some p -> p | None -> "?" in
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
              u + (if priced || tt = 0 then 0 else 1), ck + cached, cc +. cached_cost, nc +. new_cost, mc +. computed);
           let bi = max 0 (min (buckets_n - 1) (int_of_float ((ts -. since_t) /. bucket_s))) in
           let (bt, bc, bp, btot, bdur) = series.(bi) in
           let d_ms = match Util.member_f "duration_ms" rec_ with Some d -> d | None -> 0. in
           let d_s = if d_ms > 0. then d_ms /. 1000. else 0. in
           series.(bi) <- (bt, bc + ct, bp + pt, btot + tt, bdur +. d_s);
           let model = match Util.member_s "model" rec_ with Some m -> m | None -> "unknown" in
           let mtbl = match Hashtbl.find_opt bucket_models bi with
             | Some t -> t
             | None -> let t = Hashtbl.create 4 in Hashtbl.add bucket_models bi t; t
           in
           let (mc, mp, mt, mr, md) =
             match Hashtbl.find_opt mtbl model with
             | Some x -> x
             | None -> (0, 0, 0, 0, 0.0)
           in
           Hashtbl.replace mtbl model (mc + ct, mp + pt, mt + tt, mr + 1, md +. d_s);
           let gval = match Util.member_s group_by rec_ with Some g -> g | None -> "unknown" in
           let gtbl = match Hashtbl.find_opt bucket_groups bi with
             | Some t -> t
             | None -> let t = Hashtbl.create 4 in Hashtbl.add bucket_groups bi t; t
           in
           let (gc, gp, gt, gr, gd) =
             match Hashtbl.find_opt gtbl gval with
             | Some x -> x
             | None -> (0, 0, 0, 0, 0.0)
           in
           Hashtbl.replace gtbl gval (gc + ct, gp + pt, gt + tt, gr + 1, gd +. d_s);
           List.iter
             (fun f ->
                match Util.member_s f rec_ with
                | Some v -> Hashtbl.replace facet_seen (f ^ "=" ^ v) ()
                | None -> ())
             [ "provider"; "model"; "principal"; "key_id"; "session_id"; "agent_id" ];
           tot_comp := !tot_comp + ct;
           tot_prompt := !tot_prompt + pt;
           tot_total := !tot_total + tt;
           tot_req := !tot_req + 1;
           tot_dur := !tot_dur +. d_s;
           if d_ms > 0. then incr dur_known;
           recent :=
             `Assoc
               [ ("ts", (match Util.member_s "ts" rec_ with Some t -> `String t | None -> `Null));
                 ("principal", `String p);
                 ("provider", (match Util.member_s "provider" rec_ with Some x -> `String x | None -> `Null));
                 ("model", (match Util.member_s "model" rec_ with Some x -> `String x | None -> `Null));
                 ("total_tokens", `Int tt);
                 ("cost_usd", `Float cost);
                 ("completion_tokens", `Int ct);
                 ("status", (match Util.member_i "status" rec_ with Some i -> `Int i | None -> `Null));
                 ("streamed", `Bool (Util.member_b "streamed" rec_ = Some true));
                 ("duration_ms", (match Util.member_f "duration_ms" rec_ with Some d -> `Float d | None -> `Null)) ]
             :: !recent
         end
       end)
    (Ledger.records (Store.ledger cfg.store));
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
  let recent = match List.rev !recent with l -> List.filteri (fun i _ -> i < 50) l in
  let tp_buckets =
    Array.to_list
      (Array.mapi
         (fun i (t, c, p, tot, dur) ->
            let render_tbl = function
              | None -> `Assoc []
              | Some mtbl ->
                Hashtbl.fold
                  (fun name (mc, mp, mt, mr, md) acc -> (name, mc, mp, mt, mr, md) :: acc)
                  mtbl []
                |> List.sort (fun (_, a, _, _, _, _) (_, b, _, _, _, _) -> compare b a)
                |> (fun l -> List.filteri (fun k _ -> k < 8) l)
                |> List.map
                     (fun (name, mc, mp, mt, mr, md) ->
                        (name, `Assoc
                                 [ ("completion", `Int mc);
                                   ("prompt", `Int mp);
                                   ("total", `Int mt);
                                   ("requests", `Int mr);
                                   ("duration_s", `Float md);
                                   ("tok_s", `Float (if md > 0. then float_of_int mc /. md else 0.0)) ]))
                |> (fun l -> `Assoc l)
            in
            let models = render_tbl (Hashtbl.find_opt bucket_models i) in
            let groups = render_tbl (Hashtbl.find_opt bucket_groups i) in
            `Assoc
              [ ("t", `Float t);
                ("completion", `Int c);
                ("prompt", `Int p);
                ("total", `Int tot);
                ("requests", `Int (if c = 0 && p = 0 && tot = 0 then 0 else 1));
                ("duration_s", `Float dur);
                ("tok_s", `Float (if dur > 0. then float_of_int c /. dur else 0.0));
                ("models", models);
                ("groups", groups) ])
         series)
  in
  let tp_summary =
    `Assoc
      [ ("requests", `Int !tot_req);
        ("completion_tokens", `Int !tot_comp);
        ("prompt_tokens", `Int !tot_prompt);
        ("total_tokens", `Int !tot_total);
        ("duration_s", `Float !tot_dur);
        ("avg_tok_s", `Float (if !tot_dur > 0. then float_of_int !tot_comp /. !tot_dur else 0.0));
        ("wall_tok_s", `Float (if since_s > 0. then float_of_int !tot_comp /. since_s else 0.0));
        ("requests_with_duration", `Int !dur_known) ]
  in
  let facets =
    Hashtbl.fold (fun k () acc -> `String k :: acc) facet_seen []
    |> List.sort compare
  in
  let throughput_j =
    `Assoc
      [ ("bucket_s", `Float bucket_s);
        ("buckets", `List tp_buckets);
        ("summary", tp_summary);
        ("group_by", `String group_by);
        ("filters", `Assoc (List.map (fun (k, v) -> (k, `String v)) filters));
        ("facets", `List facets) ]
  in
  let s = health_summary cfg in
  `Assoc
    [ ("version", `String "0.2.0");
      ("window", `String (match window with Some w -> w | None -> "24h"));
      ("providers", `List providers);
      ("keys", `List keys);
      ("usage", usage_j);
      ("throughput", throughput_j);
      ("recent", `List recent);
      ("ledger", `Assoc
                   [ ("ok", `Bool (s.Ledger.verdict = `Ok));
                     ("records", `Int s.records);
                     ("first_bad_seq", `Null);
                     ("reason", `Null);
                     ("head_hash", `String s.head_hash) ]) ]


(* ---- Server-Sent Events (GET /ui/api/events) -------------------------- *)

(* Stream usage events on [oc], the connection's output buffer.

   The route answers with [`Expert], so cohttp has already written the
   response header; this writes only the chunked body and flushes after
   every event. [next_event q t] waits up to [t] seconds for the next
   queued event and returns [None] on timeout, which is when a keep-alive
   comment goes out. *)
let write_sse (oc : Eio.Buf_write.t) (cfg : config)
    ~next_event ~(keepalive_s : float) : unit =
  let write (s : string) =
    Eio.Buf_write.string oc s;
    Eio.Buf_write.flush oc
  in
  (* Chunked transfer encoding: hex length, CRLF, payload, CRLF. *)
  let chunk (payload : string) =
    write (Printf.sprintf "%x\r\n%s\r\n" (String.length payload) payload)
  in
  chunk ": connected\n\n";
  let (id, q) = Meter.subscribe cfg.meter in
  Fun.protect
    ~finally:(fun () -> Meter.unsubscribe cfg.meter id)
    (fun () ->
       (* Runs until the client disconnects: the write then raises, which
          Fun.protect turns into the unsubscribe above. *)
       while true do
         match next_event q keepalive_s with
         | Some ev -> chunk ("data: " ^ Yojson.Basic.to_string ev ^ "\n\n")
         | None -> chunk ": keep-alive\n\n"
       done)

(* ---- the handler ------------------------------------------------------ *)

(* [writer] is cohttp-eio's per-request writer (the connection's request
   and output buffer); a response closure writes itself through it. *)
let handle cfg (req : Http.Request.t)
    (body : Cohttp_eio__.Body.t) (writer : Cohttp_eio.Server.writer) =
  let open Cohttp in
  let respond (r : Cohttp_eio.Server.response) : unit = r writer in
  let headers = Request.headers req in
  let meth = Request.meth req in
  let path = Uri.path (Request.uri req) in
  let query = Uri.query (Request.uri req) |> Uri.encoded_of_query in
  let reply status j = respond (respond_json ~status j) in
  let deny status ~reason ~message = respond (refuse ~status ~reason ~message) in
  if meth = `GET && (path = "/ui" || path = "/ui/") then
    (try respond (respond_html ~status:`OK (ui_html ()))
     with e ->
       ignore e;
       deny `Not_found ~reason:"ui_unavailable" ~message:"dashboard asset not found")
  else if meth = `GET && path = "/ui/api/summary" then
    let q = Uri.query (Request.uri req) in
    let one name = match List.assoc_opt name q with Some (v :: _) when v <> "" -> Some v | _ -> None in
    let window = one "window" in
    let filters =
      List.filter_map (fun k -> match one k with Some v -> Some (k, v) | None -> None)
        [ "provider"; "model"; "principal"; "key_id" ]
    in
    let group_by =
      match one "group_by" with
      | Some g when List.mem g [ "model"; "provider"; "principal"; "key_id"; "session_id"; "agent_id" ] -> g
      | _ -> "model"
    in
    let bucket_s =
      match one "bucket_s" with
      | Some v -> (try Some (float_of_string v) with _ -> None)
      | None -> None
    in
    reply `OK (ui_summary cfg ~window ~filters ~group_by ?bucket_s ())
  else if meth = `GET && path = "/health" then
    let s = health_summary cfg in
    reply `OK
      (`Assoc
         [ ("ok", `Bool true);
           ("version", `String "0.2.0");
           ("ledger", `Assoc [("ok", `Bool (s.Ledger.verdict = `Ok)); ("records", `Int s.records)]);
           ("providers", `List (List.map (fun (n, _) -> `String n) (Store.load_providers cfg.store)));
           ("cost", `Assoc
                      [ ("total_usd", `Float s.cost_usd);
                        ("cached_input_usd", `Float s.cached_cost_usd);
                        ("new_inference_usd", `Float s.new_inference_cost_usd);
                        ("computed_usd", `Float s.computed_cost_usd) ]) ])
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
                   (* Only the top-level "model" and "stream" fields are
                      needed; scanning for them avoids parsing the whole
                      body (prompts can be tens of KB). *)
                   let raw = Util.top_level_raw_fields [ "model"; "stream" ] body_str in
                   let model =
                     match List.assoc_opt "model" raw with
                     | Some v ->
                       (match Yojson.Basic.from_string v with
                        | `String m -> m | _ -> "" | exception _ -> "")
                     | None -> ""
                   in
                   let streamed =
                     match List.assoc_opt "stream" raw with
                     | Some v ->
                       (match Yojson.Basic.from_string v with
                        | `Bool b -> b | _ -> false | exception _ -> false)
                     | None -> false
                   in
                   let target = join_url p.base_uri upstream_path query in
                   let req_id = Util.random_hex 8 in
                   let t_start = Unix.gettimeofday () in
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
                              pool_call cfg.pool ~sw ~headers:out_headers ~meth ~target
                                ~body:out_body)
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
                          let duration_ms = (Unix.gettimeofday () -. t_start) *. 1000.0 in
                          let session_id =
                            match Http.Header.get headers "x-session-id" with
                            | Some v when v <> "" -> Some (String.trim v)
                            | _ -> (match Http.Header.get headers "x-dsh-session" with
                                    | Some v when v <> "" -> Some (String.trim v) | _ -> None)
                          in
                          let agent_id =
                            match Http.Header.get headers "x-agent-id" with
                            | Some v when v <> "" -> Some (String.trim v)
                            | _ -> (match Http.Header.get headers "x-agent" with
                                    | Some v when v <> "" -> Some (String.trim v) | _ -> None)
                          in
                          Meter.charge cfg.meter ~key ~provider ~model ~usage ~price
                            ~request_id:req_id ~status:(Code.code_of_status status)
                            ~streamed:is_sse ~disconnected:false
                            ~duration_ms ?session_id ?agent_id ())

(* Server callback. The SSE route answers with [`Expert] so it can stream
   through the connection's output buffer; every other route delegates to
   [handle] and is wrapped in the normal [`Response] closure. *)
let handle_action cfg (req : Http.Request.t)
    (body : Cohttp_eio__.Body.t) : Cohttp_eio.Server.response_action =
  let open Cohttp in
  let path = Uri.path (Request.uri req) in
  let meth = Request.meth req in
  if meth = `GET && path = "/ui/api/events" then
    `Expert
      (Response.make ~status:`OK
         ~headers:
           (Http.Header.of_list
              [ ("content-type", "text/event-stream");
                ("cache-control", "no-cache");
                ("connection", "keep-alive");
                ("x-accel-buffering", "no") ])
         (),
       fun _ic oc ->
         (match cfg.next_event with
          | Some next_event -> write_sse oc cfg ~next_event ~keepalive_s:15.0
          | None -> ()))
  else
    `Response (fun writer -> handle cfg req body writer)

(* Run the proxy server. Blocks forever (until the process is signalled).
   With [workers] > 1, N Eio domains each accept connections on their own
   SO_REUSEPORT listener bound to the same address. The store, meter and
   ledger writer are shared and thread-safe; each domain gets its own HTTP
   client. *)
(** Parse an IPv4 dotted-quad into 4 raw bytes (Eio's Ipaddr has no string
    parser; [Ipaddr.of_raw] wants the raw octets). *)
let ipv4_of_string (s : string) : Eio.Net.Ipaddr.v4v6 =
  match String.split_on_char '.' s with
  | [a; b; c; d] ->
    (try
       let n x =
         let v = int_of_string x in
         if v < 0 || v > 255 then failwith "out of range" else v
       in
       let octets = List.map n [a; b; c; d] in
       let raw = String.init 4 (fun i -> Char.chr (List.nth octets i)) in
       Eio.Net.Ipaddr.of_raw raw
     with _ -> failwith ("llmproxy: invalid --host IPv4 address: " ^ s))
  | _ -> failwith ("llmproxy: invalid --host IPv4 address: " ^ s)

let run cfg ~env ~host ~port ?(workers = 1) () =
  (* --host accepts a comma-separated list so one gateway can serve both
     loopback (host DSH) and the cell bridge address (cells). *)
  let hosts =
    String.split_on_char ',' host
    |> List.map String.trim
    |> List.filter (fun h -> h <> "")
  in
  let hosts = if hosts = [] then ["127.0.0.1"] else hosts in
  let bind_addrs =
    List.map (fun h ->
        if h = "127.0.0.1" || h = "localhost" then
          `Tcp (Eio.Net.Ipaddr.V4.loopback, port)
        else `Tcp (ipv4_of_string h, port))
      hosts
  in
  let workers = max 1 workers in
  let net = Eio.Stdenv.net env in
  let domain_mgr = Eio.Stdenv.domain_mgr env in
  let serve_domain () =
    Eio.Switch.run @@ fun sw ->
    (* Bind every configured address; an address that cannot be bound (e.g.
       the cell bridge 10.200.0.1 before it is created) is skipped with a
       warning as long as at least one listener comes up. *)
    let sockets =
      List.filter_map (fun (addr, h) ->
          try
            Some (Eio.Net.listen ~sw ~reuse_addr:true ~reuse_port:(workers > 1)
                    ~backlog:256 net addr)
          with exn ->
            Printf.eprintf "llmproxy: cannot listen on %s:%d (%s); skipping\n%!"
              h port (Printexc.to_string exn);
            None)
        (List.combine bind_addrs hosts)
    in
    if sockets = [] then failwith "llmproxy: no listen address could be bound";
    let client = make_client net in
    let pool = make_pool ~net ~sw in
    let cfg = { cfg with client; pool } in
    let server =
      Cohttp_eio.Server.make_response_action
        ~callback:(fun _conn req body -> handle_action cfg req body)
        ()
    in
    (* run one Cohttp_eio server per listener, all in this domain *)
    List.iter (fun socket ->
        Eio.Fiber.fork ~sw (fun () ->
            Cohttp_eio.Server.run ~on_error:(fun e ->
                if cfg.debug then prerr_endline ("proxy connection error: " ^ Printexc.to_string e))
              socket server))
      sockets;
    (* keep this domain alive until the switch closes *)
    Eio.Fiber.await_cancel ()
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
