let check b msg = if not b then failwith msg
let () =
  let a = Session_sandbox_service.args ~session_dir:"/tmp/s" ~fs_grants:[`Assoc [("mode",`String "ro");("path",`String "/data")]] ~device_grants:[ "/dev/null" ] ~unshare_user:true in
  check (List.mem "--unshare-user" a) "user";
  check (List.mem "--ro-bind" a) "ro";
  check (List.mem "--dev-bind" a) "dev";
  print_endline "ok - session sandbox service"
