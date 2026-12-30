let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_quota_response () =
  check (Cell_quota_response.ledger_path ~cell_dir:"/c" = "/c/quota/ledger.json") "ledger";
  let s = Cell_quota_response.base_state ~cell_id:"c" ~port:9 ~tokens_per_hour:10 ~ledger:"/l" in
  check (Json_util.int_default "port" s 0 = 9) "state";
  let s2 = Cell_quota_response.ledger_error s "bad" in
  check (Json_util.string_default "ledger_error" s2 "" = "bad") "error";
  let r = Cell_quota_response.reset_response ~cell_id:"c" in
  check (Json_util.bool_default "reset" r false) "reset";
  check (Json_util.int_default "tokens_used" (Cell_quota_response.reset_ledger ~cell_id:"c" ~reset_at:"now") 0 = 0) "ledger";
  check (Cell_quota_response.quota_subcommands = [ "show"; "proxy"; "reset" ]) "subs"

let () = test_quota_response (); print_endline "ok - cell quota response"
