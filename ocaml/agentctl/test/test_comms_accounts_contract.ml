let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_accounts () =
  check (Comms_accounts_contract.accounts_path ~cell_dir:"/c" = "/c/agent-xmpp/accounts.json") "path";
  check (Comms_accounts_contract.jid ~name:"a" ~domain:"d" = "a@d") "jid";
  check (List.length (Comms_accounts_contract.register_argv ~binary:"b" ~name:"n" ~domain:"d" ~password:"p") = 5) "argv";
  check (Comms_accounts_contract.password_sha256 "p" <> "") "sha";
  check (Comms_accounts_contract.existing_password ~accounts:(`Assoc [ ("a", `Assoc [ ("password", `String "p") ]) ]) ~name:"a" = Some "p") "existing";
  check (Comms_accounts_contract.accounts_file_mode = 0o600) "mode";
  check (Comms_accounts_contract.password_bytes = 18) "bytes"

let () = test_accounts (); print_endline "ok - comms accounts contract"
