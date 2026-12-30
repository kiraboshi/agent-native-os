let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_tail () =
  check (Bootstrap_tail_contract.seed_task ~cell_id:"c" |> fun s -> String.length s > 0) "seed";
  check (List.length (Bootstrap_tail_contract.seed_argv ~as_:"a" ~channel:"tasks" ~text:"t") = 6) "argv";
  check (Bootstrap_tail_contract.is_online_message (`Assoc [ ("text", `String "cell.online") ])) "online";
  check (not (Bootstrap_tail_contract.is_online_message (`Assoc [ ("text", `String "no") ]))) "offline";
  check (Bootstrap_tail_contract.online_timeout_default = 60.0) "timeout";
  check (Bootstrap_tail_contract.bootstrap_default_steps = [ "quota"; "comms"; "dsh"; "seed"; "register" ]) "steps";
  check (Bootstrap_tail_contract.bootstrap_active_status = "active") "status"

let () = test_tail (); print_endline "ok - bootstrap tail contract"
