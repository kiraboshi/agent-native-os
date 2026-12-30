let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-fleet-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  let cdir = Filename.concat (Filename.concat root "cells") "c-1" in
  State_store.rec_mkdir cdir;
  State_store.write_cell root "c-1" (`Assoc [("id",`String "c-1");("status",`String "active");("tier",`String "same-uid");("mirror",`Assoc [("integrity",`String "best")]);("audit",`Assoc [("verified",`Bool true)])]);
  let r = Fleet_service.run root in
  check (Json_util.int_default "count" r 0 = 1) "count";
  print_endline "ok - fleet service")
