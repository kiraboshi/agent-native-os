let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_accounts () =
  check (Comms_accounts.jid ~name:"lead" ~domain:"d" = "lead@d") "jid";
  let j = Comms_accounts.accounts_update ~existing:(`Assoc [ ("x", `String "y") ]) ~name:"lead" ~domain:"d" ~password:"p" in
  check (match j with `Assoc f -> List.mem_assoc "lead" f | _ -> false) "update";
  check (Comms_accounts.password_hash "p" |> String.length = 64) "hash";
  let ok, over = Comms_accounts.shared_vhost_budget ~accounts:2 ~accounts_max:2 ~bytes:10 ~bytes_max:10 in
  check (ok && over = []) "budget";
  check (not (Comms_accounts.shared_vhost_at_cap ~accounts:1 ~accounts_max:2)) "cap";
  check (Comms_accounts.register_usage_error |> String.length > 0) "usage"

let () = test_accounts (); print_endline "ok - comms accounts"
