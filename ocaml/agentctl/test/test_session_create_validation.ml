let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_validation () =
  check (Session_create_validation.network_mode ~host_policy:"isolated" ~requested:(Some "host") = Ok "isolated") "ceiling";
  check (Session_create_validation.network_mode ~host_policy:"egress" ~requested:None = Ok "isolated") "egress";
  check (Session_create_validation.missing_isolation_tools ~network_mode:"isolated" ~available:[ "unshare" ] = [ "nsenter"; "ip" ]) "tools";
  check (match Session_create_validation.parse_env [ "A=1" ] with Ok [ ("A", "1") ] -> true | _ -> false) "env";
  check (match Session_create_validation.parse_env [ "A" ] with Error _ -> true | _ -> false) "bad env";
  check (match Session_create_validation.parse_fs_grants [ "ro:/tmp" ] with Ok [ ("ro", "/tmp") ] -> true | _ -> false) "fs";
  check (match Session_create_validation.parse_device_grants [ "relative" ] with Error _ -> true | _ -> false) "device"

let () = test_validation (); print_endline "ok - session create validation"
