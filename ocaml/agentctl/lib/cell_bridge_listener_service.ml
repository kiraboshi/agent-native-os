(** P2 cell bridge listener: bind, receive one envelope, update health. *)

let run ~root ~socket ~timeout ~once ?(drain=false) ?(gap_timeout=0.0) ?cell ?key () =
  let path = Option.value ~default:(Cell_bridge_service.socket_path root) socket in
  if Sys.file_exists path then (try Unix.unlink path with _ -> ());
  let fd = Unix.socket Unix.PF_UNIX Unix.SOCK_DGRAM 0 in
  Unix.bind fd (Unix.ADDR_UNIX path);
  Unix.chmod path 0o600;
  Unix.setsockopt_float fd Unix.SO_RCVTIMEO timeout;
  let buf = Bytes.create 65536 in
  let received = ref 0 in
  let sequences = Hashtbl.create 8 in
  let rec loop () =
    try
      let n = Unix.recv fd buf 0 65536 [] in
      let body = Bytes.sub_string buf 0 n in
      (match key with
       | Some k ->
           let sep = String.index_opt body '.' in
           let payload_opt = match sep with Some i -> let mac = String.sub body 0 i in let payload = String.sub body (i+1) (n-i-1) in if Cell_bridge_service.verify_envelope ~key:k ~body:payload ~mac then Some payload else None | None -> None in
           (match payload_opt with
            | None ->
                (match cell with Some cid -> ignore (Audit_store.append_cell root cid ~action:"cell.report_bad_sig" ~detail:(`Assoc [ ("seq", `Int 0) ])) | None -> ());
                loop ()
            | Some payload ->
                let seq = match Yojson.Safe.from_string payload with `Assoc f -> Json_util.int_default "seq" (`Assoc f) 0 | _ -> 0 in
                if Cell_bridge_sequence_service.update ~state:sequences ~cell:(Option.value ~default:"default" cell) ~seq then (
                  (match cell with Some cid -> ignore (Audit_store.append_cell root cid ~action:"cell.report" ~detail:(`Assoc [ ("seq", `Int seq) ])) | None -> ());
                  incr received))
       | None -> incr received);
      let health = match cell with
        | Some cid -> Cell_bridge_health_service.update ~path:(Cell_bridge_service.health_path root) ~cell:cid ~now:(Unix.gettimeofday ()) ~gap_timeout
        | None -> `Assoc [ ("cells", `Assoc [ ("last_received_bytes", `Int n); ("last_received_at", `String (Json_util.now_iso ())) ]) ]
      in
      State_store.atomic_write ~mode:0o600 (Cell_bridge_service.health_path root) health;
      if once || drain then ()
      else loop ()
    with Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK | Unix.EINTR), _, _) -> ()
  in
  loop ();
  Unix.close fd;
  (try Unix.unlink path with _ -> ());
  Json_util.with_ok true (`Assoc [ ("socket", `String path); ("received", `Int !received) ])
