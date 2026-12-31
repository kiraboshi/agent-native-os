let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_comms () =
  let s = Comms_commands_contract.stop_response ~cell_id:"c" ~stopped:[123] in
  check (Json_util.list_default "stopped" s |> List.length = 1) "stop";
  let st = Comms_commands_contract.status_response ~cell_id:"c" ~isolated:true ~prosody_port:5222 ~prosody_open:true ~msgboard_port:8080 ~msgboard_open:false in
  check (Json_util.bool_default "isolated" st false) "status";
  check (match Comms_commands_contract.status_health_fields ~health:(Some (`Assoc [])) ~error:None with [ ("health", _) ] -> true | _ -> false) "health";
  check (match Comms_commands_contract.bad_state_error ~status:"active" with `Assoc _ -> true | _ -> false) "error";
  let c = Comms_commands_contract.active_status_update ~cell:(`Assoc [ ("status", `String "stopped") ]) ~last_activity:"now" in
  check (Json_util.string_default "status" c "" = "active") "update"

let () = test_comms (); print_endline "ok - comms commands contract"
