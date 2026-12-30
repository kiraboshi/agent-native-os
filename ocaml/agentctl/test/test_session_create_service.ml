let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-create-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  match Session_create_service.create ~root ~display:99 ~cdp_port:9225 ~http_port:18765 ~network_mode:"host" ~fail_closed:false ~sandbox:false ~fs_grants:[] ~device_grants:[] ~service_account:None ~force:false ~environment:[] () with
  | Error _ -> failwith "create"
  | Ok j -> check (Json_util.string_default "status" j "" = "created") "status"; print_endline "ok - session create service")
