(* Tests for the read-write reconciler's apply actions, using temp dirs and a
   local HTTP mock (no host state is touched). *)

let fail m = Printf.printf "FAIL: %s\n" m; exit 1
let ok name c = if not c then fail name else Printf.printf "ok: %s\n" name

let rec mkdir_p d = if not (Sys.file_exists d) then (mkdir_p (Filename.dirname d); try Unix.mkdir d 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ())

let write p s = mkdir_p (Filename.dirname p); let oc = open_out_bin p in output_string oc s; close_out oc


let with_tmp f =
  let d = Filename.concat (Filename.get_temp_dir_name ()) (Printf.sprintf "registry-apply-%d" (Random.bits ())) in
  mkdir_p d;
  let r = f d in
  ignore (Sys.command (Printf.sprintf "rm -rf %s" (Filename.quote d)));
  r

let () =
  (* 1. wake task written into a cell schedule storage, idempotent by title *)
  with_tmp (fun root ->
      let cell = Filename.concat root "cells/c-test" in
      let sched = Filename.concat cell "dsh-home/storages/schedule.json" in
      write sched "{\"tables\":{\"tasks\":{\"t1\":{\"record\":{\"id\":\"t1\",\"title\":\"existing\"},\"status\":\"enabled\"}}}}";
      let reg = Filename.concat root "agents.json" in
      write reg "{\"version\":1,\"agents\":[{\"id\":\"a\",\"team\":\"t\",\"status\":\"installed\",\"preset\":\"p\",\"bundle\":\"b\",\"channels\":{\"xmpp\":{\"account\":\"a@localhost\",\"wake\":{\"task\":\"Wake (a)\"}}}}]}";
      let scope = { Registry.cell = Some "c-test"; root } in
      let first = Registry.apply_wake ~scope "Wake (a)" in
      ok "wake applied" (fst first = "applied");
      let second = Registry.apply_wake ~scope "Wake (a)" in
      ok "wake idempotent" (fst second = "present");
      let tasks = Registry.schedule_tasks ~scope () in
      (match tasks with
       | Some ts -> ok "wake title present" (List.mem "Wake (a)" ts && List.mem "existing" ts)
       | None -> fail "schedule storage unreadable"));

  (* 2. msgboard invite via the cell operator token and a local mock server *)
  with_tmp (fun root ->
      let cell = Filename.concat root "cells/c-mb" in
      write (Filename.concat cell "cell.json") "{\"ports\":{\"msgboard\":19998}}";
      write (Filename.concat cell "comms/msgboard/board-data/operator.token") "operator-secret-token\n";
      let pid = Unix.fork () in
      if pid = 0 then (
        let ic = Unix.open_process_in "python3 -c 'import http.server\nclass H(http.server.BaseHTTPRequestHandler):\n  def do_POST(self):\n    n=int(self.headers.get(\"content-length\",0)); b=self.rfile.read(n); print(\"GOT\", self.path, b.decode(), flush=True); self.send_response(201); self.end_headers()\n  def log_message(self,*a): pass\nhttp.server.HTTPServer((\"127.0.0.1\",19998),H).handle_request()' > /tmp/mb-mock.log 2>&1" in
        ignore (Unix.close_process_in ic);
        exit 0);
      Unix.sleepf 0.8;
      let scope = { Registry.cell = Some "c-mb"; root } in
      let r = Registry.apply_msgboard ~scope ~dry_run:false "registry-probe" in
      ok "msgboard invite applied" (fst r = "applied");
      (try Unix.kill pid Sys.sigterm with _ -> ());
      (try ignore (Unix.waitpid [] pid) with _ -> ());
      (* token must never appear in the result detail *)
      ok "token not in output" (not (String.length (snd r) > 0 && (try ignore (Str.search_forward (Str.regexp_string "operator-secret-token") (snd r) 0); true with Not_found -> false))));
  Printf.printf "all registry apply tests passed\n"
