let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_bridge_commands () =
  check (Bridge_commands_contract.bridge_subcommands = [ "start"; "listen"; "drain"; "status" ]) "subs";
  check (match Cli_surface.validate_sub ~action:"bridge" ~sub:"stop" with Error _ -> true | Ok () -> false) "stop rejected";
  check (Cli_surface.validate_sub ~action:"bridge" ~sub:"status" = Ok ()) "status accepted";
  let r = Bridge_commands_contract.bridge_added_response ~ok:true ~cell_id:"c" in
  check (Json_util.string_default "bridge" r "" = "added") "added";
  let a = Bridge_commands_contract.bridge_argv ~python:"py" ~bridge_script:"b" ~cell_root:"/c" ~cell_id:"c" ~socket:"/s" in
  check (List.length a = 8) "argv";
  let m = Bridge_commands_contract.mirror_status_response ~cell_id:"c" ~integrity:"best" ~spool_records:1 ~lag:0 ~quarantined:false ~spool_dir:"/s" ~parent_ok:true ~parent_records:0 ~parent_last_hash:None ~parent_reason:None in
  check (Json_util.int_default "spool_records" m 0 = 1) "mirror";
  check (Bridge_commands_contract.mirror_error = "agentctl cell mirror: status|listen") "error"

let () = test_bridge_commands (); print_endline "ok - bridge commands contract"
