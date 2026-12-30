let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_doctor_more () =
  let alive = List.map (fun k -> (k, true)) Doctor_checks.required_session_processes in
  check (not (Doctor_checks.session_unhealthy ~status:"running" ~alive)) "healthy";
  check (Doctor_checks.session_unhealthy ~status:"running" ~alive:(List.filter (fun (k, _) -> k <> "cua") alive)) "unhealthy";
  let s = Doctor_checks.sessions_summary ~rows:[ ("s", "running", alive) ] in
  check (Json_util.bool_default "ok" s false) "summary";
  check (Doctor_checks.doctor_overall ~checks:[ ("a", true) ]) "overall";
  check (Json_util.bool_default "ok" (Doctor_checks.root_check ~uid:0) false) "root"

let () = test_doctor_more (); print_endline "ok - doctor checks more"
