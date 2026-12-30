let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_register () =
  check (Comms_register_contract.shared_vhost_mode ~xmpp:(`Assoc [ ("mode", `String "shared-vhost") ])) "shared";
  check (Comms_register_contract.config_path ~cell_dir:"/c" ~shared_vhost:false ~shared_cfg:"/s" = "/c/comms/prosody/prosody.cfg.lua") "cfg";
  check (Comms_register_contract.name_required_error = "--name required") "name";
  let r = Comms_register_contract.success_response ~jid:"a@b" in
  check (Json_util.string_default "jid" r "" = "a@b") "response";
  let d = Comms_register_contract.audit_detail ~jid:"a@b" ~password:"p" in
  check (String.length (Json_util.string_default "password_sha256" d "") = 64) "hash";
  check (Comms_register_contract.register_exit_usage = 2) "exit"

let () = test_register (); print_endline "ok - comms register contract"
