let check b msg = if not b then failwith msg
let with_root f = let d=Filename.temp_file "agentctl-host-" "" in Sys.remove d; Unix.mkdir d 0o700; let c ()=ignore(Sys.command(Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x=f d in c(); x with e->c(); raise e
let () = with_root (fun root ->
  match Host_commands.host_create ~root ~host_id:"h1" ~force:false ~display_base:200 ~port_base:20000 ~network_policy:"isolated" ~service_account:None ~stage_dir:"/tmp/no" with
  | Error _ -> failwith "create"
  | Ok j -> check (Json_util.string_default "id" j "" = "h1") "id"; print_endline "ok - host commands service account")
