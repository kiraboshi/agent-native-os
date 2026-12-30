let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_network () =
  check (Policy.host_network_policy () = "isolated") "default";
  let s = `Assoc [ ("network_policy", `String "egress") ] in
  check (Policy.host_network_policy ~state:s () = "egress") "configured";
  check (Policy.isolation_active ~network_policy:"none" ~bwrap_available:true = false) "none";
  check (Policy.isolation_active ~network_policy:"loopback-only" ~bwrap_available:true) "active";
  check (match Policy.egress_decision ~mode:"host" ~netns_pid:(Some 1) with Error _ -> true | _ -> false) "host"

let test_isolation () =
  let r = Policy.isolation_record ~tier:"same-uid" ~active:true ~cgroup_applied:true ~seccomp_supported:true in
  check (Json_util.bool_default "mount_ns" r false) "mount";
  check (Json_util.string_default "hidepid" r "" = "pidns") "hidepid";
  let r = Policy.isolation_record ~tier:"service-account" ~active:true ~cgroup_applied:false ~seccomp_supported:false in
  check (Json_util.bool_default "setpriv" r false) "setpriv";
  check (Json_util.string_default "hidepid" r "" = "2") "hidepid 2";
  let r = Policy.isolation_record ~tier:"same-uid" ~active:false ~cgroup_applied:false ~seccomp_supported:false in
  check (Json_util.string_default "caveat" r "" <> "") "caveat"

let test_budget () =
  let r = Policy.session_budget_check ~memory_max:"8G" ~requested_sessions:2 ~session_memory_bytes:(Int64.mul 4L (Int64.mul 1024L (Int64.mul 1024L 1024L))) in
  check (Json_util.bool_default "ok" r false) "within";
  let r = Policy.session_budget_check ~memory_max:"4G" ~requested_sessions:2 ~session_memory_bytes:(Int64.mul 4L (Int64.mul 1024L (Int64.mul 1024L 1024L))) in
  check (not (Json_util.bool_default "ok" r true)) "over";
  check (Policy.tier2_missing ~tier:"service-account" ~root:false ~owns_tree:true ~sudoers_rule:false = [ "sudoers_rule" ]) "tier2"

let () =
  List.iter (fun (name, f) -> try f (); print_endline ("ok - " ^ name) with e -> Printf.eprintf "FAIL - %s: %s\n" name (Printexc.to_string e); exit 1)
    [ ("network policy", test_network); ("isolation record", test_isolation); ("budget", test_budget) ]
