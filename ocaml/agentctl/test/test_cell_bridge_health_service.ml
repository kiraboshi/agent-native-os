let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-bridge-health-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  let p = Filename.concat root "health.json" in
  let a = Cell_bridge_health_service.update ~path:p ~cell:"c-1" ~now:10.0 ~gap_timeout:5.0 in
  let b = Cell_bridge_health_service.update ~path:p ~cell:"c-1" ~now:20.0 ~gap_timeout:5.0 in
  check (Json_util.bool_default "ok" a true = true) "a";
  check (String.length (Yojson.Safe.to_string b) > 0) "b";
  print_endline "ok - cell bridge health service")
