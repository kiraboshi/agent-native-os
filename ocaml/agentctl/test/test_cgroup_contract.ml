let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_cgroup () =
  check (Cgroup_contract.default_limits ~cpus:2 ~pids:1024 ~memory_mb:4096 |> List.assoc "cpu.max" = "200000 100000") "cpu";
  check (Cgroup_contract.limit_env_override ~env:[ ("X", "1") ] ~name:"X" ~default:"d" = "1") "override";
  check (Cgroup_contract.controller_available ~controllers:[ "memory" ] ~controller:"memory") "controller";
  let r = Cgroup_contract.enabled_record ~path:"/p" ~parent:"/parent" ~controllers:[ "cpu" ] ~limits:[] in
  check (Json_util.bool_default "enabled" r false) "record";
  check (Cgroup_contract.missing_controllers ~controllers:[ "cpu" ] = [ "memory"; "pids" ]) "missing";
  check (Cgroup_contract.cgroup_child ~parent:"/cg" ~session_id:"s" = "/cg/agentctl-s") "child"

let () = test_cgroup (); print_endline "ok - cgroup contract"
