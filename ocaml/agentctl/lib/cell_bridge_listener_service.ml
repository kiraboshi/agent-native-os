(** P2 cell bridge listener: bind, receive one envelope, update health. *)

let run ~root ~socket ~timeout ~once ?(gap_timeout=0.0) ?cell () =
  let path = Option.value ~default:(Cell_bridge_service.socket_path root) socket in
  if Sys.file_exists path then (try Unix.unlink path with _ -> ());
  let fd = Unix.socket Unix.PF_UNIX Unix.SOCK_DGRAM 0 in
  Unix.bind fd (Unix.ADDR_UNIX path);
  Unix.chmod path 0o600;
  Unix.setsockopt_float fd Unix.SO_RCVTIMEO timeout;
  let buf = Bytes.create 65536 in
  let received = ref 0 in
  let rec loop () =
    try
      let n = Unix.recv fd buf 0 65536 [] in
      incr received;
      let health = match cell with
        | Some cid -> Cell_bridge_health_service.update ~path:(Cell_bridge_service.health_path root) ~cell:cid ~now:(Unix.gettimeofday ()) ~gap_timeout
        | None -> `Assoc [ ("cells", `Assoc [ ("last_received_bytes", `Int n); ("last_received_at", `String (Json_util.now_iso ())) ]) ]
      in
      State_store.atomic_write ~mode:0o600 (Cell_bridge_service.health_path root) health;
      if once then ()
      else loop ()
    with Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK | Unix.EINTR), _, _) -> ()
  in
  loop ();
  Unix.close fd;
  (try Unix.unlink path with _ -> ());
  Json_util.with_ok true (`Assoc [ ("socket", `String path); ("received", `Int !received) ])
