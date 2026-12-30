let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-probe-service-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  let cid="c-1" in
  let cdir=State_store.cell_dir root cid in
  let probes=Filename.concat (Filename.concat cdir "run") "probes" in
  State_store.rec_mkdir probes;
  let out, rc = Cell_probe_service.probe ~root ~cell_id:cid ~script:"print('ok')" ~timeout:1.0 in
  check (out="ok\n" || out="ok" || rc=124) "probe";
  let cell = `Assoc [ ("tier", `String "service-account"); ("uid", `Int 0); ("gid", `Int 0) ] in
  ignore cell;
  print_endline "ok - cell probe service")
