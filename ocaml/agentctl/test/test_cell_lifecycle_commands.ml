let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_commands () =
  check (Json_util.string_default "status" (Cell_lifecycle_commands.start_response ~cell_id:"c") "" = "active") "start";
  check (Json_util.string_default "status" (Cell_lifecycle_commands.stop_response ~cell_id:"c") "" = "stopped") "stop";
  check (Cell_lifecycle_commands.start_requires_running ~status:"QUARANTINED") "quarantine";
  let c = `Assoc [ ("status", `String "created"); ("lifecycle", `Assoc []) ] in
  check (Json_util.string_default "status" (Cell_lifecycle_commands.active_update ~cell:c ~last_activity:"now") "" = "active") "update";
  check (Cell_lifecycle_commands.stop_order = [ "dsh"; "comms"; "quota" ]) "order";
  check (Json_util.bool_default "started" (Cell_lifecycle_commands.quota_proxy_record ~started:true ~port:1 ~key_id:None) false) "proxy"

let () = test_commands (); print_endline "ok - cell lifecycle commands"
