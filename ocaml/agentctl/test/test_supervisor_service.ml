let check b msg = if not b then failwith msg
let () =
  let cell = `Assoc [ ("cgroup", `Assoc [ ("path", `String "agentctl-cells.slice/cell-c-1.slice") ]) ] in
  ignore (Supervisor_service.cgroup_dir ~cell);
  check (List.mem 1 (Supervisor_service.pid_tree 1) || Supervisor_service.pid_tree 1 = []) "pid tree";
  let root = Filename.temp_file "agentctl-supervisor-" "" in Sys.remove root; Unix.mkdir root 0o700;
  let cid = "c-1" in
  let cdir = Filename.concat (Filename.concat root "cells") cid in State_store.rec_mkdir cdir;
  State_store.write_cell root cid (`Assoc [ ("id", `String cid); ("tier", `String "service-account"); ("uid", `Int 0); ("gid", `Int 0) ]);
  ignore (Supervisor_service.spawn ~env:None ~root ~cell_id:cid ~services:[]);
  ignore (Sys.command (Printf.sprintf "rm -rf %s" (Filename.quote root)));
  print_endline "ok - supervisor service"
