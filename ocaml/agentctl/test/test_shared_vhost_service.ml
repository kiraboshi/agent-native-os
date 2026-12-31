let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-shared-vhost-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  let cid = "c-1" in
  let cdir = Filename.concat (Filename.concat root "cells") cid in
  State_store.rec_mkdir cdir;
  State_store.write_cell root cid (`Assoc [("id",`String cid);("xmpp",`Assoc [("domain",`String "c-1.cells.local");("muc_domain",`String "muc.c-1.cells.local");("mode",`String "shared-vhost")])]);
  let r = Shared_vhost_service.run ~root ~mode:"status" in
  check (Json_util.int_default "count" r 0 = 1) "count";
  check (Sys.file_exists (Json_util.string_default "config" r "")) "config";
  check (Json_util.member "accounting" r <> None) "accounting";
  check (Json_util.member "budgets" r <> None) "budgets";
  print_endline "ok - shared vhost service")
