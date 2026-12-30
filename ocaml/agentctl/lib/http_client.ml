(** Minimal HTTP/1.1 client over Unix sockets for the P2 executor. *)

let read_all fd =
  let buf = Buffer.create 4096 in
  let chunk = Bytes.create 4096 in
  let rec loop () =
    match Unix.read fd chunk 0 4096 with
    | 0 -> Buffer.contents buf
    | n -> Buffer.add_subbytes buf chunk 0 n; loop ()
    | exception Unix.Unix_error (Unix.EINTR, _, _) -> loop ()
  in
  loop ()

let request ~host ~port ~method_ ~path ~headers ~body ~timeout =
  let addr = Unix.ADDR_INET (Unix.inet_addr_of_string host, port) in
  let fd = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
  (try Unix.connect fd addr with e -> Unix.close fd; raise e);
  (try Unix.setsockopt_float fd Unix.SO_RCVTIMEO timeout with Unix.Unix_error _ -> ());
  (try Unix.setsockopt_float fd Unix.SO_SNDTIMEO timeout with Unix.Unix_error _ -> ());
  let body = Option.value ~default:"" body in
  let base = Printf.sprintf "%s %s HTTP/1.1\r\nHost: %s:%d\r\nConnection: close\r\n" method_ path host port in
  let hs = List.map (fun (k, v) -> k ^ ": " ^ v ^ "\r\n") headers in
  let req = base ^ String.concat "" hs ^ (if body <> "" then Printf.sprintf "Content-Length: %d\r\n" (String.length body) else "") ^ "\r\n" ^ body in
  ignore (Unix.write_substring fd req 0 (String.length req));
  let raw = read_all fd in
  Unix.close fd;
  match String.index_opt raw '\r' with
  | None -> failwith "http: empty response"
  | Some i -> (
      let status_line = String.sub raw 0 i in
      let status =
        match String.split_on_char ' ' status_line with
        | _ :: code :: _ -> (try int_of_string code with _ -> 0)
        | _ -> 0
      in
      let sep = "\r\n\r\n" in
      let head_end = match String.index_opt raw '\n' with Some n -> n + 1 | None -> i + 2 in
      let rest = String.sub raw head_end (String.length raw - head_end) in
      let headers, body =
        match String.index_opt rest '\r' with
        | None -> ([], rest)
        | Some _ ->
            let rec_ = Str.regexp "\r\n\r\n" in
            (try
               ignore (Str.search_forward rec_ rest 0);
               let hpart = String.sub rest 0 (Str.match_beginning ()) in
               let bpart = String.sub rest (Str.match_end ()) (String.length rest - Str.match_end ()) in
               let headers =
                 String.split_on_char '\n' hpart |> List.filter_map (fun line ->
                     let line = String.trim line in
                     match String.index_opt line ':' with
                     | None -> None
                     | Some j ->
                         Some (String.lowercase_ascii (String.trim (String.sub line 0 j)), String.trim (String.sub line (j + 1) (String.length line - j - 1))))
               in
               (headers, bpart)
             with Not_found -> ([], rest))
      in
      ignore sep;
      { Dsh_api.status; headers; body })
