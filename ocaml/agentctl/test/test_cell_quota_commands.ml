let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_quota_commands () =
  let cell = `Assoc [ ("id", `String "c-1"); ("quota", `Assoc [ ("port", `Int 18888); ("tokens_per_hour", `Int 1000) ]) ] in
  let s = Cell_quota_commands.quota_state ~cell ~cell_dir:"/c" in
  check (Json_util.int_default "port" s 0 = 18888) "state";
  let l = Cell_quota_commands.reset_ledger ~cell_id:"c-1" ~reset_at:"now" in
  check (Json_util.int_default "tokens_used" l 1 = 0) "reset";
  check (Json_util.bool_default "reset" (Cell_quota_commands.reset_response ~cell_id:"c-1") false) "response";
  check (Cell_quota_commands.quota_subs = [ "show"; "reset"; "proxy" ]) "subs";
  check (Json_util.bool_default "stopped" (Cell_quota_commands.proxy_stop_response ~cell_id:"c" ~stopped:true) false) "stop"

let () = test_quota_commands (); print_endline "ok - cell quota commands"
