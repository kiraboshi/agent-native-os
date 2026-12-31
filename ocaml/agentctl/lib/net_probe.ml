(** Bounded TCP connect probes shared by controller checks. *)

let tcp_open ~host ~port ~timeout =
  if host = "" || port <= 0 then false
  else
    try
      let fd = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
      Unix.set_nonblock fd;
      (try Unix.connect fd (Unix.ADDR_INET (Unix.inet_addr_of_string host, port))
       with Unix.Unix_error (Unix.EINPROGRESS, _, _) | Unix.Unix_error (Unix.EWOULDBLOCK, _, _) -> ());
      let _, w, _ = Unix.select [] [ fd ] [] timeout in
      let ok = w <> [] && Unix.getsockopt_error fd = None in
      Unix.close fd;
      ok
    with _ -> false
