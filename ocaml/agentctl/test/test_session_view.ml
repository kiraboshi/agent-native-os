let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_view () =
  let p = Session_view.paths ~dir:"/d" ~home:"/h" ~xauthority:"/x" ~chrome_profile:"/c" ~cua_socket:"/s" ~cua_browser_socket:"/b" ~audit:"/a" ~manifest:"/m" ~desktop_manifest:"/dm" in
  check (match Json_util.member "dir" p with Some (`String "/d") -> true | _ -> false) "paths";
  let v = Session_view.base_view ~id:"s" ~status:"running" ~host_id:None ~host_root:"/r" ~service_account:None ~display:":98" ~cdp_port:9225 ~http_port:18765 ~screen:"1280x800x24" ~cua_mode:"standard" ~network_mode:"isolated" ~sandbox_policy:None ~egress_policy:None ~fail_closed:false ~paths:p ~pids:[] in
  check (Json_util.string_default "display" v "" = ":98") "view";
  check (not (Session_view.network_isolated ~network_mode:"isolated" ~netns_pid:None)) "netns";
  check (Session_view.foreground_input ~xprop_stdout:"_NET_ACTIVE_WINDOW(WINDOW): window id # 0x1") "foreground";
  check (Session_view.service_child_uids_ok ~expected_uid:1000 ~pids:[ ("netns", 0); ("xvfb", 1000) ]) "uids"

let () = test_view (); print_endline "ok - session view"
