let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_bootstrap () =
  check (Bootstrap_contract.ordered_steps = [ "quota"; "comms"; "dsh"; "seed"; "register" ]) "steps";
  check (Bootstrap_contract.parse_only (Some "quota, seed") = Some [ "quota"; "seed" ]) "only";
  check (Bootstrap_contract.wants None "comms") "want";
  check (not (Bootstrap_contract.wants (Some [ "quota" ]) "comms")) "not want";
  check (Bootstrap_contract.selected_steps (Some [ "seed"; "quota" ]) = [ "quota"; "seed" ]) "selected";
  let r = Bootstrap_contract.active_response ~cell_id:"c" in
  check (Json_util.string_default "status" r "" = "active") "response";
  check (Bootstrap_contract.online_timeout_default = 60.0) "timeout";
  check (Bootstrap_contract.online_poll_interval = 2.0) "poll"

let () = test_bootstrap (); print_endline "ok - bootstrap contract"
