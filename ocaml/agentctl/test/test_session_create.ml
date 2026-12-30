let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_create () =
  check (Session_create.resolve_network ~host_policy:"isolated" ~requested:(Some "host") = Ok "isolated") "ceiling";
  check (Session_create.resolve_network ~host_policy:"egress" ~requested:None = Ok "isolated") "egress";
  check (Session_create.resolve_network ~host_policy:"host" ~requested:None = Ok "host") "host";
  check (match Session_create.parse_env [ "A=1"; "B=x=y" ] with Ok [ ("A", "1"); ("B", "x=y") ] -> true | _ -> false) "env";
  check (match Session_create.parse_env [ "BAD" ] with Error _ -> true | _ -> false) "bad env";
  let d = Session_create.create_data ~id:"session-98" ~display:98 ~cdp_port:9225 ~http_port:18765 ~network_mode:"isolated" ~fail_closed:false ~sandbox:false ~fs_grants:(`List []) ~device_grants:(`List []) ~service_account:None ~host_id:None ~environment:(Some [ ("A", "1") ]) in
  check (Json_util.int_default "display" d 0 = 98) "data";
  check (Session_create.exists_error ~id:"s" |> String.length > 0) "error"

let () = test_create (); print_endline "ok - session create"
