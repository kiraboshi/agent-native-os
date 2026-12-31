(** Pure shared-vhost accounting and budget contracts. *)

let default_accounts_max = 50
let default_bytes_max = 104857600
let budget ~accounts ~bytes ~accounts_max ~bytes_max =
  let over = (if accounts_max > 0 && accounts > accounts_max then [ "accounts" ] else []) @ (if bytes_max > 0 && bytes > bytes_max then [ "bytes" ] else []) in
  let ok = over = [] in
  `Assoc [ ("ok", `Bool ok); ("reason", if ok then `Null else `String "budget_exceeded"); ("over", `List (List.map (fun s -> `String s) over)); ("accounts", `Int accounts); ("accounts_max", `Int accounts_max); ("bytes", `Int bytes); ("bytes_max", `Int bytes_max) ]
let accounting ~cell_id ~data_dir ~accounts ~bytes = `Assoc [ ("cell", `String cell_id); ("data_dir", `String data_dir); ("accounts", `Int accounts); ("bytes", `Int bytes) ]
let accounts_max ~xmpp = match Json_util.member "shared_accounts_max" xmpp with Some (`Int n) -> n | _ -> default_accounts_max
let bytes_max ~xmpp = match Json_util.member "shared_bytes_max" xmpp with Some (`Int n) -> n | _ -> default_bytes_max
let count_accounts ~files = List.length (List.filter (fun p -> Filename.check_suffix p ".dat") files)
let total_bytes ~sizes = List.fold_left ( + ) 0 sizes
let record_accounting ~cell ~accounting ~budget = let xmpp = match Json_util.member "xmpp" cell with Some (`Assoc f) -> f | _ -> [] in let updated = List.remove_assoc "shared_accounting" (List.remove_assoc "shared_budget" xmpp) @ [ ("shared_accounting", accounting); ("shared_budget", budget) ] in match cell with `Assoc f -> `Assoc (("xmpp", `Assoc updated) :: List.remove_assoc "xmpp" f) | _ -> cell
let accounting_key = "shared_accounting"
let budget_key = "shared_budget"
let accounts_key = "accounts"
let bytes_key = "bytes"
let accounts_max_key = "accounts_max"
let bytes_max_key = "bytes_max"
let reason_key = "reason"
let reason_budget_exceeded = "budget_exceeded"
let over_key = "over"
let ok_key = "ok"
let cell_key = "cell"
let data_dir_key = "data_dir"
let xmpp_key = "xmpp"
let shared_accounts_max_key = "shared_accounts_max"
let shared_bytes_max_key = "shared_bytes_max"
let accounts_dir_name = "accounts"
let accounts_suffix = ".dat"
let over_accounts = "accounts"
let over_bytes = "bytes"
let default_accounts_max_value = 50
let default_bytes_max_value = 104857600
let budget_reason_none = `Null
let budget_ok_key = "ok"
let budget_over_key = "over"
let budget_accounts_key = "accounts"
let budget_accounts_max_key = "accounts_max"
let budget_bytes_key = "bytes"
let budget_bytes_max_key = "bytes_max"
let budget_reason_key = "reason"
let budget_reason_exceeded = "budget_exceeded"
let budget_default_accounts = 0
let budget_default_bytes = 0
let budget_default_accounts_max = 50
let budget_default_bytes_max = 104857600
let budget_accounts_over = "accounts"
let budget_bytes_over = "bytes"
let budget_ok = true
let budget_not_ok = false
let accounting_cell_key = "cell"
let accounting_data_dir_key = "data_dir"
let accounting_accounts_key = "accounts"
let accounting_bytes_key = "bytes"
let accounting_default_accounts = 0
let accounting_default_bytes = 0
let accounting_scan_recursive = true
let accounting_count_files = true

let dir_bytes p =
  let rec go p =
    if not (Sys.file_exists p) then 0
    else if Sys.is_directory p then Sys.readdir p |> Array.to_list |> List.fold_left (fun a n -> a + go (Filename.concat p n)) 0
    else (try (Unix.stat p).st_size with _ -> 0)
  in
  go p

let count_dat p =
  if not (Sys.file_exists p && Sys.is_directory p) then 0
  else Sys.readdir p |> Array.to_list |> List.filter (fun n -> Filename.check_suffix n ".dat") |> List.length

let budget_for_cell ~root ~cell =
  let xmpp = match Json_util.member "xmpp" cell with Some x -> x | None -> `Assoc [] in
  let shared = Filename.concat (Paths.runtime_of_root root) "xmpp-shared" in
  let domain = match Json_util.member "xmpp" cell with Some x -> Json_util.string_default "domain" x "" | None -> "" in
  let data_dir = Msgboard_argv_contract.shared_vhost_data_dir ~shared_xmpp_dir:shared ~domain in
  let accounts = count_dat (Filename.concat data_dir "accounts") in
  let bytes = dir_bytes data_dir in
  budget ~accounts ~bytes ~accounts_max:(accounts_max ~xmpp) ~bytes_max:(bytes_max ~xmpp)
