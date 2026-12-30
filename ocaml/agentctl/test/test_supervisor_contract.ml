let check b msg = if not b then failwith msg

let () =
  let argv =
    Supervisor_contract.supervisor_argv ~python:"python3" ~supervisor_bin:"sup.py" ~run_dir:"/r" ~log:"/r/log"
      ~cgroup:(Some "/cg") [ ("prosody", [ "prosody"; "-F" ]); ("msgboard", [ "msgboard" ]) ]
  in
  check (List.hd argv = "python3") "python";
  check (List.mem "--cgroup" argv) "cgroup";
  check (List.length (List.filter (fun x -> x = "--service") argv) = 2) "services";
  check (Supervisor_contract.control_add_path ~run_dir:"/r" ~name:"dsh" = "/r/control/add/dsh") "add path";
  check (Supervisor_contract.supervisor_pid_path ~run_dir:"/r" = "/r/supervisor.pid") "pid path";
  check (Supervisor_contract.control_request ~action:"stop" ~name:"dsh" ~cmd:[] ~env:None = `String "dsh") "stop request";
  print_endline "ok - supervisor contract"
