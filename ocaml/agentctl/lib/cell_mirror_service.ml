(** P2 cell mirror status and socket append service. *)

let status ~root ~cell_id =
  match State_store.read_cell root cell_id with
  | Error e -> Error e
  | Ok cell ->
      let cdir = State_store.cell_dir root cell_id in
      let spool = Filename.concat (Filename.concat cdir "mirror") "spool" in
      let records = if Sys.file_exists spool && Sys.is_directory spool then Sys.readdir spool |> Array.to_list |> List.filter (fun n -> Filename.check_suffix n ".json") |> List.sort String.compare else [] in
      let lag = match records with
        | [] -> 0
        | _ ->
            let seqs = List.filter_map (fun n -> match int_of_string_opt (Filename.chop_suffix n ".json") with Some i -> Some i | None -> None) records |> List.sort compare in
            (match seqs with [] -> 0 | xs -> if List.hd xs > 1 then List.nth xs (List.length xs - 1) - List.length xs + 1 else 0)
      in
      let runtime = Filename.concat root "runtime" in
      let parent = Cell_audit.mirror_verify (Mirror_store.mirror_chain_path runtime cell_id) in
      let integrity = match Json_util.member "mirror" cell with Some m -> Json_util.string_default "integrity" m "" | None -> "" in
      let quarantined = Json_util.string_default "status" cell "" = "QUARANTINED" in
      Ok (Cell_audit.mirror_view ~cell_id ~integrity ~spool_records:(List.length records) ~lag ~quarantined ~spool_dir:spool ~parent_mirror:parent)

let append ~root ~cell_id ~cell_rec =
  match State_store.read_cell root cell_id with
  | Error _ -> false
  | Ok _ ->
      let runtime = Filename.concat root "runtime" in
      ignore (Mirror_store.append_mirror_record ~runtime ~cid:cell_id ~cell_rec);
      true

let listen ~root ~socket ~timeout =
  let runtime = Filename.concat root "runtime" in
  let path = Option.value ~default:(Mirror_store.mirror_socket_path runtime) socket in
  State_store.rec_mkdir (Filename.dirname path);
  if Sys.file_exists path then (try Unix.unlink path with _ -> ());
  let fd = Unix.socket Unix.PF_UNIX Unix.SOCK_STREAM 0 in
  Unix.bind fd (Unix.ADDR_UNIX path);
  Unix.chmod path 0o660;
  Unix.listen fd 8;
  Unix.setsockopt_float fd Unix.SO_RCVTIMEO 1.0;
  let deadline = if timeout > 0.0 then Some (Unix.gettimeofday () +. timeout) else None in
  let appended = ref 0 in
  let running = ref true in
  while !running do
    if (match deadline with Some d -> Unix.gettimeofday () > d | None -> false) then running := false
    else
      try
        let conn, _ = Unix.accept fd in
        let buf = Bytes.create 65536 in
        let all = Buffer.create 4096 in
        let rec read () = let n = Unix.recv conn buf 0 65536 [] in if n > 0 then (Buffer.add_subbytes all buf 0 n; read ()) in
        (try read () with Unix.Unix_error _ -> ());
        Unix.close conn;
        String.split_on_char '\n' (Buffer.contents all) |> List.iter (fun line ->
            if String.trim line <> "" then
              try
                let req = Yojson.Safe.from_string line in
                let cid = Json_util.string_default "cell_id" req "" in
                let rec_ = match Json_util.member "cell_rec" req with Some v -> v | None -> `Assoc [] in
                if cid <> "" && append ~root ~cell_id:cid ~cell_rec:rec_ then incr appended
              with _ -> ())
      with Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK | Unix.EINTR), _, _) -> ()
  done;
  Unix.close fd;
  (try Unix.unlink path with _ -> ());
  `Assoc [ ("ok", `Bool true); ("appended", `Int !appended) ]
