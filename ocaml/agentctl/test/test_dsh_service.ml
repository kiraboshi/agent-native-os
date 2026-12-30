let check b msg = if not b then failwith msg

let set_policy_none cell =
  match cell with
  | `Assoc f ->
      let network = match List.assoc_opt "network" f with Some (`Assoc n) -> n | _ -> [] in
      let network = ("policy", `String "none") :: List.remove_assoc "policy" network in
      `Assoc (("network", `Assoc network) :: List.remove_assoc "network" f)
  | _ -> cell


let with_root f =
  let d = Filename.temp_file "agentctl-dsh-service-" "" in
  Sys.remove d;
  Unix.mkdir d 0o700;
  let cleanup () = ignore (Sys.command (Printf.sprintf "rm -rf %s" (Filename.quote d))) in
  try let x = f d in cleanup (); x with e -> cleanup (); raise e

let write_cell root =
  let spec = Spec.parse Spec.default_toml in
  match Cell_create.create ~root ~euid:1000 ~egid:1000 spec with
  | Error _ -> failwith "create"
  | Ok c -> c

let start_fake_server port =
  let script = Printf.sprintf "import http.server,sys\nclass H(http.server.BaseHTTPRequestHandler):\n def do_GET(self):\n  if self.path.startswith('/connect'):\n   self.send_response(302); self.send_header('Set-Cookie','sid=abc; Path=/'); self.end_headers()\n  else:\n   self.send_response(404); self.end_headers()\n def do_POST(self):\n  n=int(self.headers.get('Content-Length','0')); b=self.rfile.read(n).decode()\n  import json; d=json.loads(b); rid=d['rpcId']\n  val={'sessionId':'s-1'} if self.path.endswith('/session/create') else {'accepted':True}\n  out=json.dumps({'type':'server-response','rpcId':rid,'result':{'ok':True,'value':val}}).encode()\n  self.send_response(200); self.send_header('Content-Type','application/json'); self.send_header('Content-Length',str(len(out))); self.end_headers(); self.wfile.write(out)\n def log_message(self,*a): pass\nhttp.server.HTTPServer(('127.0.0.1',%d),H).serve_forever()\n" port in
  let path = Filename.temp_file "fake-dsh-" ".py" in
  let oc = open_out path in output_string oc script; close_out oc;
  let pid = Host_executor.spawn_detached ~argv:["python3";path] ~log_path:(path^".log") ~pidfile:(path^".pid") in
  (try ignore (Host_executor.wait_port ~port ~secs:5.0 ()) with _ -> ());
  pid

let test_session () =
  with_root (fun root ->
    let cell = write_cell root in
    let cid = Json_util.string_default "id" cell "" in
    let cdir = State_store.cell_dir root cid in
    let run = Filename.concat cdir "run" in
    State_store.rec_mkdir run;
    let oc = open_out (Filename.concat run "dsh.log") in output_string oc "dsh web: http://127.0.0.1:19380/?token=tok123\n"; close_out oc;
    let cell = set_policy_none cell in
    let cell = match Json_util.member "ports" cell with Some (`Assoc f) -> let f = List.map (fun (k,v) -> if k="dsh_web" then (k,`Int 19380) else (k,v)) f in (match cell with `Assoc x -> `Assoc (("ports",`Assoc f)::List.remove_assoc "ports" x) | _ -> cell) | _ -> cell in
    State_store.write_cell root cid cell;
    let pid = start_fake_server 19380 in
    let r = Dsh_service.session ~root ~cell_id:cid in
    ignore (Host_executor.stop_pid ~pid ~secs:1.0 ());
    check (Json_util.bool_default "ok" r false) "session ok";
    check (Json_util.string_default "session_id" r "" = "s-1") "session id")

let () = try test_session (); print_endline "ok - dsh service" with e -> Printf.eprintf "FAIL - dsh service: %s\n" (Printexc.to_string e); exit 1
