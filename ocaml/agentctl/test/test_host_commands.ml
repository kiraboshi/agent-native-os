let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg
let with_root f = let d = Filename.temp_file "agentctl-host-" "" in Sys.remove d; Unix.mkdir d 0o700; let cleanup () = ignore (Sys.command (Printf.sprintf "rm -rf %s" (Filename.quote d))) in try let x = f d in cleanup (); x with e -> cleanup (); raise e

let test_host () =
  with_root (fun root ->
      check (match Host_commands.host_create ~root ~host_id:"h-1" ~force:false ~display_base:200 ~port_base:20000 ~network_policy:"isolated" ~service_account:None ~stage_dir:"/stage" with Ok j -> Json_util.string_default "id" j "" = "h-1" | _ -> false) "create";
      check (match Host_commands.host_create ~root ~host_id:"h-1" ~force:false ~display_base:200 ~port_base:20000 ~network_policy:"isolated" ~service_account:None ~stage_dir:"/stage" with Error _ -> true | _ -> false) "duplicate";
      check (match Host_commands.host_show ~root ~host_id:"h-1" with Ok _ -> true | _ -> false) "show";
      check (match Host_commands.host_list ~root with `Assoc f -> List.assoc_opt "hosts" f <> None | _ -> false) "list")

let () = test_host (); print_endline "ok - host commands"
