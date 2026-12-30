let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_llmproxy () =
  check (Llmproxy_bin_contract.stage_binary = "/var/lib/agentctl-service/llmproxy/bin/llmproxy") "stage";
  check (Llmproxy_bin_contract.repo_wrapper ~root:"/r" = "/r/bin/llmproxy") "wrapper";
  check (Llmproxy_bin_contract.result_binary ~root:"/r" = "/r/result-llmproxy/bin/llmproxy") "result";
  check (Llmproxy_bin_contract.build_binary ~root:"/r" = "/r/ocaml/llmproxy/_build/default/bin/main.exe") "build";
  check (Llmproxy_bin_contract.is_wrapper "/r/bin/llmproxy") "is wrapper";
  check (not (Llmproxy_bin_contract.python_fallback)) "no python";
  check (Llmproxy_bin_contract.search_order = [ "stage"; "repo-wrapper"; "PATH" ]) "order"

let () = test_llmproxy (); print_endline "ok - llmproxy bin contract"
