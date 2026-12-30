let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_identity () =
  let j = Doctor.identity ~root:"/r" ~runtime:"/rt" ~uid:1000 ~host_id:(Some "h") ~session:None in
  check (Json_util.string_default "host_id" j "" = "h") "host";
  let s = `Assoc [ ("id", `String "session-98"); ("status", `String "created"); ("network_mode", `String "isolated") ] in
  let j = Doctor.identity ~root:"/r" ~runtime:"/rt" ~uid:1000 ~host_id:None ~session:(Some s) in
  check (Json_util.string_default "session" j "" = "session-98") "session"

let test_doctor () =
  let out = Doctor.doctor ~uid:1000 ~stage_dir:"/tmp/none" ~isolation_binaries:[ "setpriv" ] ~bwrap_path:None ~systemd_unit:false ~sessions:[] ~audit_results:[] in
  check (match Json_util.member "checks" out with Some (`Assoc f) -> List.mem_assoc "sessions" f | _ -> false) "checks"

let () = test_identity (); test_doctor (); print_endline "ok - doctor"
