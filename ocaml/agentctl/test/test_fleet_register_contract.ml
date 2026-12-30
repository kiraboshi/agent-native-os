let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_fleet_register () =
  check (Fleet_register_contract.fleet_path ~runtime:"/r" = "/r/cells/fleet.json") "path";
  let r = Fleet_register_contract.register_record ~cell_id:"c" ~tier:"t" ~domain:"d" ~port_base:1 ~display_base:2 ~registered_at:"now" in
  check (Json_util.string_default "id" r "" = "c") "record";
  let f = Fleet_register_contract.register ~fleet:Fleet_register_contract.fleet_default ~cell_id:"c" ~record:r in
  check (Json_util.member "cells" f <> None) "register";
  check (Fleet_register_contract.bootstrap_steps = [ "quota"; "comms"; "dsh"; "engine"; "seed"; "register" ]) "steps";
  check (Fleet_register_contract.bootstrap_only ~only:(Some "quota,seed") "seed") "only";
  check (Fleet_register_contract.fleet_version = 1) "version"

let () = test_fleet_register (); print_endline "ok - fleet register contract"
