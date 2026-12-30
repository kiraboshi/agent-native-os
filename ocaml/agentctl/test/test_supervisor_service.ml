let check b msg = if not b then failwith msg
let () =
  let cell = `Assoc [ ("cgroup", `Assoc [ ("path", `String "agentctl-cells.slice/cell-c-1.slice") ]) ] in
  ignore (Supervisor_service.cgroup_dir ~cell);
  check (List.mem 1 (Supervisor_service.pid_tree 1) || Supervisor_service.pid_tree 1 = []) "pid tree";
  print_endline "ok - supervisor service"
