let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-supervisor-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  let cid = "c-1" in
  let run = Filename.concat (Filename.concat (Filename.concat root "cells") cid) "run" in
  State_store.rec_mkdir run;
  let sup = Unix.fork () in
  if sup = 0 then (Unix.sleep 2; exit 0);
  let oc = open_out (Filename.concat run "supervisor.pid") in output_string oc (string_of_int sup); close_out oc;
  check (Supervisor_service.supervisor_alive ~root cid) "alive";
  print_endline "ok - supervisor service")
