(* A compiled load generator for llmproxy: N concurrent sessions, each a
   keep-alive loop of POST /p/fake/chat/completions. Latency percentiles are
   computed locally and printed as JSON, so the client is not the bottleneck
   (unlike a Python thread-per-session harness).

   Usage:
     loadgen --port 18080 --sessions 200 --duration 5 [--key KEY] [--path /p/fake/chat/completions]

   Each session uses [--key] if given, otherwise key i of [--keys-file]
   (one proxy key per line). *)

let now () = Unix.gettimeofday ()

let pct sorted p =
  if sorted = [] then 0.
  else
    let n = List.length sorted in
    let i = min (n - 1) (int_of_float (float_of_int n *. p)) in
    List.nth sorted i

let () =
  let port = ref 18080 in
  let sessions = ref 10 in
  let duration = ref 5.0 in
  let key = ref None in
  let keys_file = ref None in
  let path = ref "/p/fake/chat/completions" in
  let model = ref "fake/model" in
  let args = Array.to_list Sys.argv |> List.tl in
  let rec parse = function
    | "--port" :: v :: r -> port := int_of_string v; parse r
    | "--sessions" :: v :: r -> sessions := int_of_string v; parse r
    | "--duration" :: v :: r -> duration := float_of_string v; parse r
    | "--key" :: v :: r -> key := Some v; parse r
    | "--keys-file" :: v :: r -> keys_file := Some v; parse r
    | "--path" :: v :: r -> path := v; parse r
    | "--model" :: v :: r -> model := v; parse r
    | _ :: r -> parse r
    | [] -> ()
  in
  parse args;
  let keys =
    match !keys_file, !key with
    | Some f, _ ->
      List.filter (fun l -> String.trim l <> "") (String.split_on_char '\n' (In_channel.with_open_text f In_channel.input_all))
    | None, Some k -> [k]
    | None, None -> []
  in
  let keys = Array.of_list keys in
  let body =
    Yojson.Basic.to_string
      (`Assoc [("model", `String !model);
               ("messages", `List [`Assoc [("role", `String "user"); ("content", `String "hi")]]);
               ("max_tokens", `Int 8)])
  in
  let target = Uri.of_string (Printf.sprintf "http://127.0.0.1:%d%s" !port !path) in
  Eio_main.run @@ fun env ->
  let net = Eio.Stdenv.net env in
  let clock = Eio.Stdenv.clock env in
  let all = ref [] in
  let total_err = ref 0 in
  let total_ok = ref 0 in
  let stop = ref false in
  let start = now () in
  let deadline = start +. !duration in
  Eio.Switch.run @@ fun sw ->
  let client = Cohttp_eio.Client.make ~https:None net in
  let session i =
    let k = keys.(i mod Array.length keys) in
    let rec loop () =
      if !stop || now () >= deadline then ()
      else begin
        let t0 = now () in
        (try
           let headers =
             Http.Header.of_list
               [("authorization", "Bearer " ^ k); ("content-type", "application/json")]
           in
           let resp, resp_body =
             Cohttp_eio.Client.call client ~sw ~headers ~chunked:false `POST target
               ~body:(Eio.Flow.string_source body)
           in
           let buf = Buffer.create 256 in
           (match Eio.Buf_read.of_flow ~max_size:max_int (resp_body :> _ Eio.Flow.source) |> fun b -> Eio.Buf_read.take_all b with
            | s -> Buffer.add_string buf s
            | exception _ -> ());
           let st = Http.Response.status resp in
           ignore st;
           ignore resp;
           all := (now () -. t0) :: !all;
           incr total_ok
         with _ -> incr total_err);
        loop ()
      end
    in
    loop ()
  in
  let fibers = List.init !sessions (fun i -> Eio.Fiber.fork ~sw (fun () -> session i)) in
  ignore fibers;
  Eio.Time.sleep clock !duration;
  stop := true;
  let sorted = List.sort compare !all in
  let wall = now () -. start in
  Printf.printf
    "{\"sessions\":%d,\"ok\":%d,\"err\":%d,\"rps\":%.1f,\"p50_ms\":%.1f,\"p95_ms\":%.1f,\"p99_ms\":%.1f}\n%!"
    !sessions !total_ok !total_err (float_of_int !total_ok /. wall)
    (pct sorted 0.5 *. 1000.) (pct sorted 0.95 *. 1000.) (pct sorted 0.99 *. 1000.)
