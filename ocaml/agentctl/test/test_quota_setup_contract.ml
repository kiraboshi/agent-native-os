let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_quota_setup () =
  check (Json_util.string_default "state" (Quota_setup_contract.state_response ~state:"/s") "" = "/s") "state";
  check (Quota_setup_contract.provider_error ~env:"E" = "no E credential on the controller") "error";
  check (List.length (Quota_setup_contract.key_issue_argv ~binary:"b" ~state:"/s" ~cell_id:"c" ~provider:"p" ~max_tokens:1) = 11) "key argv";
  check (List.length (Quota_setup_contract.provider_add_argv ~binary:"b" ~state:"/s" ~provider:"p" ~base_url:"u" ~key_file:"k") = 11) "provider argv";
  let added, xs = Quota_setup_contract.gateway_egress ~gateway:(Some "http://h:1") ~existing:[] in
  check (added && xs = [ "h tcp 1" ]) "egress";
  check (Quota_setup_contract.quota_key_file_name = "cell-key.json") "file"

let () = test_quota_setup (); print_endline "ok - quota setup contract"
