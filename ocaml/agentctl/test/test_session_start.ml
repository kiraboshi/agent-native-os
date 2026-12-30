let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_start () =
  let d = Session_start.cgroup_defaults ~pids:1024 ~memory_mb:4096 ~cpus:2 in
  check (List.assoc "cpu.max" d = "200000 100000") "cpu";
  let limits = Session_start.cgroup_limits ~controllers:[ "cpu"; "memory" ] d in
  check (match List.assoc_opt "pids.max" limits with Some (`Assoc f) -> List.assoc_opt "applied" f = Some (`Bool false) | _ -> false) "not delegated";
  let req = Session_start.session_required_processes ~network_mode:"isolated" ~atspi:true ~cua_mode:"bounded" in
  check (List.mem "netns" req && List.mem "atspi" req && List.mem "cua_browser" req) "required";
  check (not (Session_start.start_already_running ~status:"running" ~pids:[] ~required:req)) "not alive";
  check (List.length (Session_start.isolate_holder_argv ~unshare:"unshare" ~sleep:"sleep") = 5) "argv"

let () = test_start (); print_endline "ok - session start"
