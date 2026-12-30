let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_host_config () =
  check (Host_config_contract.host_lock_name "t1" = ".t1.host.lock") "lock";
  check (Host_config_contract.host_root ~base:"/r" ~host_id:(Some "t1") = "/r/hosts/t1") "root";
  check (Host_config_contract.runtime_dir ~root:"/r" ~runtime_arg:None ~env_runtime:None = "/r/runtime") "runtime";
  check (Host_config_contract.sessions_dir "/r/runtime" = "/r/runtime/sessions") "sessions";
  check (Host_config_contract.evidence_dir "/r" = "/r/evidence") "evidence";
  check (Host_config_contract.host_id ~cli:(Some "h") ~env:(Some "e") = "h") "id";
  check (Host_config_contract.stage_dir ~cli:None ~env:None ~default:"/s" = "/s") "stage";
  let r = Host_config_contract.host_config_record ~host_id:"h" ~root:"/r" ~runtime:"/rt" ~sessions:"/rt/s" ~stage_dir:"/s" in
  check (Json_util.string_default "host_id" r "" = "h") "record"

let () = test_host_config (); print_endline "ok - host config contract"
