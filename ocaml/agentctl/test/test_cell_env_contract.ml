let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_env () =
  let e = Cell_env_contract.base_env ~path:"/b" ~home:"/h" ~dsh_home:"/d" ~profile:"p" ~c2s:5222 ~domain:"x" ~muc_domain:"m" ~config_dir:"/c" ~cell_id:"c" ~msgboard_url:"u" ~dsh_web_url:"w" in
  check (List.assoc "CELL_ID" e = "c") "cell";
  let e2 = Cell_env_contract.add_optional_env ~name:"X" ~value:(Some "y") e in
  check (List.assoc "X" e2 = "y") "add";
  check (Cell_env_contract.msgboard_token ~tokens:(`Assoc [ ("cell-lead", `Assoc [ ("token", `String "t") ]) ]) = Some "t") "token";
  check (Cell_env_contract.account_password ~accounts:(`Assoc [ ("cell-lead", `Assoc [ ("password", `String "p") ]) ]) = Some "p") "password";
  check (Cell_env_contract.xmpp_name = "cell-lead") "name";
  check (Cell_env_contract.path_default = "/usr/bin:/bin") "path"

let () = test_env (); print_endline "ok - cell env contract"
