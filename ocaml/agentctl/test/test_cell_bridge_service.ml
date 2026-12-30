let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-bridge-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  let r = Cell_bridge_service.status ~root in
  check (Json_util.member "cells" r <> None || Json_util.member "note" r <> None) "status";
  let m = Cell_bridge_service.envelope_mac ~key:"k" ~body:"b" in
  check (Cell_bridge_service.verify_envelope ~key:"k" ~body:"b" ~mac:m) "mac";
  print_endline "ok - cell bridge service")
