let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_spawn () =
  check Spawn_contract.log_parent_created "log";
  check Spawn_contract.spawn_new_session "session";
  check (Spawn_contract.cgroup_attach ~pid:12 = "12") "attach";
  check (Spawn_contract.wrapper_child_pid ~parent:1 ~child:(Some 2) = 2) "child";
  check (Spawn_contract.wrapper_child_pid ~parent:1 ~child:None = 1) "fallback";
  check (Spawn_contract.should_attach_cgroup (Some "/cg")) "cgroup";
  check (String.length (Spawn_contract.cgroup_attach_warning ~pid:1 ~cgroup:"/cg" ~error:"e") > 0) "warning"

let () = test_spawn (); print_endline "ok - spawn contract"
