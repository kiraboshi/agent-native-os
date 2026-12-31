(** P2 cell service probes executed by the cell supervisor. *)

let token () =
  let raw = Digest.to_hex (Digest.string (Printf.sprintf "%.6f:%d" (Unix.gettimeofday ()) (Unix.getpid ()))) in
  String.sub raw 0 6

let probe ~root ~cell_id ~script ~timeout =
  let cdir = State_store.cell_dir root cell_id in
  let id = Cell_probe.probe_id ~pid:(Unix.getpid ()) ~suffix:(token ()) in
  let dir = Cell_probe.probe_dir ~cell_dir:cdir ~id in
  State_store.rec_mkdir dir;
  (match State_store.read_cell root cell_id with
   | Ok cell when Json_util.string_default "tier" cell "same-uid" = "service-account" ->
       let uid = Json_util.int_default "uid" cell 0 in
       let gid = Json_util.int_default "gid" cell 0 in
       (try Unix.chown dir uid gid; Unix.chmod dir 0o700
        with _ -> (try Unix.chmod dir 0o777 with _ -> ()))
   | _ -> ());
  let oc = open_out (Cell_probe.cmd_path ~dir) in
  output_string oc script;
  close_out oc;
  let deadline = Unix.gettimeofday () +. timeout in
  let rec wait () =
    if Sys.file_exists (Cell_probe.rc_path ~dir) then ()
    else if Unix.gettimeofday () >= deadline then ()
    else (Unix.sleepf 0.05; wait ())
  in
  wait ();
  let stdout = match State_store.read_file (Cell_probe.out_path ~dir) with Some s -> s | None -> "" in
  let rc = match State_store.read_file (Cell_probe.rc_path ~dir) with Some s -> (try int_of_string (String.trim s) with _ -> Cell_probe.probe_timeout_rc) | None -> Cell_probe.probe_timeout_rc in
  ignore (Sys.command (Printf.sprintf "rm -rf %s" (Filename.quote dir)));
  (stdout, rc)

let port_open ~root ~cell_id ~port ~host ~timeout =
  let script = Cell_probe.port_probe_script ~host ~port ~timeout in
  let stdout, _ = probe ~root ~cell_id ~script ~timeout:(timeout +. 5.0) in
  Cell_probe.port_probe_open stdout

let http_get ~root ~cell_id ~port ~path ~timeout ~token =
  let hdr = match token with Some t -> Printf.sprintf "{'Authorization': 'Bearer %s'}" t | None -> "{}" in
  let script = Printf.sprintf "import json,urllib.request,sys\nreq=urllib.request.Request('http://127.0.0.1:%d%s',headers=%s)\nwith urllib.request.urlopen(req,timeout=%f) as r: sys.stdout.write(r.read().decode())" port path hdr timeout in
  let stdout, rc = probe ~root ~cell_id ~script ~timeout:(timeout +. 5.0) in
  if rc <> 0 then Error (String.trim stdout)
  else (try Ok (Yojson.Safe.from_string (String.trim stdout)) with e -> Error (Printexc.to_string e))
