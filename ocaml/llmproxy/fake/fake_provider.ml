(* A standalone OpenAI-compatible fake provider for benchmarking llmproxy.

   Unlike the Python harness it is compiled and event-loop based, so it is
   not GIL-bound and does not spawn a thread per connection. It answers:
     GET  /v1/models              -> one model with a pricing tier
     POST /v1/chat/completions    -> usage JSON, or SSE when "stream": true
   and sleeps [--delay] seconds per completion to emulate upstream latency.

   Usage: fake_provider --port 0 [--delay 0.05] [--stream]
   Prints the bound port on stdout, then serves until killed. *)

let usage_json () : Yojson.Basic.t =
  `Assoc
    [ ("prompt_tokens", `Int 100);
      ("completion_tokens", `Int 20);
      ("total_tokens", `Int 120);
      ("prompt_tokens_details", `Assoc [("cached_tokens", `Int 40)]) ]

let sse_body (usage : Yojson.Basic.t) : string =
  String.concat ""
    [ "data: {\"choices\":[{\"delta\":{\"content\":\"hi\"}}],\"usage\":null}\n\n";
      "data: " ^ Yojson.Basic.to_string (`Assoc [("choices", `List []); ("usage", usage)]) ^ "\n\n";
      "data: [DONE]\n\n" ]

let models_json : string =
  Yojson.Basic.to_string
    (`Assoc
       [ ("object", `String "list");
         ("data",
          `List
            [ `Assoc
                [ ("id", `String "fake/model");
                  ("tiers",
                   `List
                     [ `Assoc
                         [ ("tier", `String "default");
                           ("price",
                            `Assoc
                              [ ("prompt_micros_per_mtok", `Int 1000);
                                ("completion_micros_per_mtok", `Int 2000);
                                ("cached_prompt_micros_per_mtok", `Int 100) ]) ] ]) ] ]) ])

let respond ~status ~content_type ~body =
  Cohttp_eio.Server.respond_string ~status
    ~headers:(Http.Header.of_list [("content-type", content_type)]) ~body ()

let () =
  let port = ref 0 in
  let delay = ref 0.0 in
  let stream = ref false in
  let args = Array.to_list Sys.argv |> List.tl in
  let rec parse = function
    | "--port" :: p :: rest -> port := int_of_string p; parse rest
    | "--delay" :: d :: rest -> delay := float_of_string d; parse rest
    | "--stream" :: rest -> stream := true; parse rest
    | _ :: rest -> parse rest
    | [] -> ()
  in
  parse args;
  Eio_main.run @@ fun env ->
  let net = Eio.Stdenv.net env in
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let socket =
    Eio.Net.listen ~sw ~reuse_addr:true ~reuse_port:true ~backlog:256 net
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, !port))
  in
  let bound =
    match Eio.Net.listening_addr socket with
    | `Tcp (_, p) -> p
    | _ -> !port
  in
  Printf.printf "%d\n%!" bound;
  let callback _conn req body =
    let meth = Cohttp.Request.meth req in
    let path = Uri.path (Cohttp.Request.uri req) in
    let _ = body in
    if meth = `GET && Filename.check_suffix path "/models" then
      respond ~status:`OK ~content_type:"application/json" ~body:models_json
    else if meth = `POST then begin
      let body_str =
        match Eio.Buf_read.of_flow ~max_size:max_int (body :> _ Eio.Flow.source) |> fun b -> Eio.Buf_read.take_all b with
        | s -> s
        | exception _ -> ""
      in
      if !delay > 0. then Eio.Time.sleep clock !delay;
      let usage = usage_json () in
      let stream =
        !stream ||
        (try
           (match Yojson.Basic.from_string body_str with
            | `Assoc kvs -> (match List.assoc_opt "stream" kvs with Some (`Bool b) -> b | _ -> false)
            | _ -> false)
         with _ -> false)
      in
      if stream then
        respond ~status:`OK ~content_type:"text/event-stream" ~body:(sse_body usage)
      else
        respond ~status:`OK ~content_type:"application/json"
          ~body:(Yojson.Basic.to_string
                   (`Assoc [("id", `String "cmpl-1"); ("model", `String "fake/model");
                            ("usage", usage)]))
    end else
      respond ~status:`Not_found ~content_type:"application/json" ~body:"{}"
  in
  let server = Cohttp_eio.Server.make ~callback () in
  Cohttp_eio.Server.run ~on_error:(fun _ -> ()) socket server
