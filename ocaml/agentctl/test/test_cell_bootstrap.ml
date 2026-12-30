let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_bootstrap () =
  check (Cell_bootstrap.selected_steps ~only:None = Cell_bootstrap.default_steps) "default";
  check (Cell_bootstrap.selected_steps ~only:(Some "comms, dsh") = [ "comms"; "dsh" ]) "only";
  let checks = [ Cell_bootstrap.doctor_check ~name:"prosody" ~ok:false ~detail:"missing" ~required:true ] in
  let d = Cell_bootstrap.doctor_checks ~checks in
  check (not (Json_util.bool_default "ok" d true)) "doctor fail";
  let d = Cell_bootstrap.doctor_checks ~checks:[ Cell_bootstrap.doctor_check ~name:"nft" ~ok:false ~detail:"missing" ~required:false ] in
  check (Json_util.bool_default "ok" d false) "optional ok";
  check (List.assoc "AGENT_XMPP_PORT" (Cell_bootstrap.bootstrap_env ~c2s:5222 ~domain:"d" ~config_dir:"/c") = "5222") "env"

let () = test_bootstrap (); print_endline "ok - cell bootstrap"
