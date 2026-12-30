let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-fleet-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  check (not (Cell_fleet_service.tcp_probe ~host:"127.0.0.1" ~port:1)) "closed";
  ignore (Cell_fleet_service.bridge_interface_present ());
  let r = Cell_fleet_service.status ~root () in
  check (Json_util.int_default "count" r (-1) = 0) "empty";
  let w = Cell_fleet_service.watch ~root ~interval:0.0 ~max_ticks:0 in
  check (Json_util.bool_default "ok" w false) "watch";
  print_endline "ok - cell fleet service")
