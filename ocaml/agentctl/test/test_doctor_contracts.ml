let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_doctor () =
  check (Json_util.bool_default "ok" (Doctor_contracts.stage_manifest_check ~path:"/m" ~exists:true) false) "manifest";
  check (List.length (Doctor_contracts.required_isolation_binaries) = 6) "bins";
  check (Json_util.bool_default "ok" (Doctor_contracts.isolation_binaries_check ~missing:[]) false) "isolation";
  let s = Doctor_contracts.sessions_check ~rows:[ `Assoc [] ] ~unhealthy:[ "s" ] in
  check (not (Json_util.bool_default "ok" s true)) "sessions";
  let d = Doctor_contracts.doctor_result ~ok:false ~checks:(`Assoc []) in
  check (not (Json_util.bool_default "ok" d true) && Doctor_contracts.exit_code ~ok:false = 1) "result"

let () = test_doctor (); print_endline "ok - doctor contracts"
