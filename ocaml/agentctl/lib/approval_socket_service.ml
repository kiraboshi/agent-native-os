(** P2 approval broker Unix socket server. *)

let read_line fd =
  let buf = Buffer.create 256 in
  let tmp = Bytes.create 1 in
  let rec loop () =
    let n = Unix.read fd tmp 0 1 in
    if n = 0 then Buffer.contents buf
    else if Bytes.get tmp 0 = '\n' then Buffer.contents buf
    else (Buffer.add_char buf (Bytes.get tmp 0); loop ())
  in
  loop ()

let serve_one ~root ~now fd =
  if not (Approval_peer_service.allowed ~server_uid:(Unix.getuid ()) fd) then (
    let out = Yojson.Safe.to_string Approval_lifecycle.peer_error ^ "\n" in
    (try ignore (Unix.write_substring fd out 0 (String.length out)) with _ -> ());
    (try Unix.close fd with _ -> ())
  ) else (
    let line = read_line fd in
    let msg = try Yojson.Safe.from_string (String.trim line) with _ -> `Assoc [] in
    let op = Json_util.string_default "op" msg "" in
    let resp = Approval_server_service.handle ~root ~now ~op msg in
    let out = Yojson.Safe.to_string resp ^ "\n" in
    ignore (Unix.write_substring fd out 0 (String.length out));
    Unix.close fd
  )

let serve ~root ~timeout =
  let sock = Approval_server_service.socket_path root in
  let runtime = Filename.concat root "runtime" in
  State_store.rec_mkdir (Approval_store.state_dir runtime);
  if Sys.file_exists sock then (try Unix.unlink sock with _ -> ());
  let srv = Unix.socket Unix.PF_UNIX Unix.SOCK_STREAM 0 in
  Unix.bind srv (Unix.ADDR_UNIX sock);
  Unix.chmod sock 0o600;
  Unix.listen srv 16;
  let deadline = if timeout <= 0.0 then Unix.gettimeofday () +. 0.05 else Unix.gettimeofday () +. timeout in
  Unix.setsockopt_float srv Unix.SO_RCVTIMEO 0.1;
  let rec loop () =
    if Unix.gettimeofday () >= deadline then (Unix.close srv; (try Unix.unlink sock with _ -> ()))
    else
      try
        let fd, _ = Unix.accept srv in
        (try serve_one ~root ~now:(Unix.gettimeofday ()) fd with _ -> (try Unix.close fd with _ -> ()));
        loop ()
      with Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK | Unix.EINTR), _, _) -> Unix.sleepf 0.02; loop ()
  in
  loop ()
