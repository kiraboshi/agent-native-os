let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_log () =
  check (Dsh_log_contract.parse_tokens "dsh web: http://127.0.0.1:1/?token=abc" = [ "abc" ]) "parse";
  check (Dsh_log_contract.latest_token [ "dsh web: http://x/?token=a"; "dsh web: http://y/?token=b" ] = Some "b") "latest";
  check (Dsh_log_contract.token_source_path ~cell_dir:"/c" ~name:"dsh.log" = "/c/run/dsh.log") "source";
  check (Dsh_log_contract.token_path ~cell_dir:"/c" = "/c/dsh-token") "path";
  check (Dsh_log_contract.parse_token_or_cached ~texts:[] ~cached:(Some "cached") = Some "cached") "cached";
  check (Dsh_log_contract.token_sources = [ "dsh.log"; "supervisor.log" ]) "sources"

let () = test_log (); print_endline "ok - dsh log contract"
