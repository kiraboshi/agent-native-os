let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_doctor () =
  let b = Doctor.doctor_binaries ~paths:[ ("setpriv", Some "/bin/sh"); ("unshare", None); ("nsenter", None); ("ip", None); ("useradd", None); ("groupadd", None) ] in
  check (not (Json_util.bool_default "ok" b true)) "missing binaries";
  let s = Doctor.doctor_sessions ~sessions:[] in
  check (Json_util.bool_default "ok" s false) "empty sessions";
  let r = Doctor.doctor_response [ ("root", `Assoc [ ("ok", `Bool true) ]) ] in
  check (Json_util.bool_default "ok" r false) "response"

let () = test_doctor (); print_endline "ok - doctor checks"
