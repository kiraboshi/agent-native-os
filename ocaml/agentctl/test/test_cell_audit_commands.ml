let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_audit_commands () =
  let out, ok = Cell_audit_commands.chains_result ~cell_id:"c-1" ~chains:[ ("a", `Assoc [ ("ok", `Bool true) ]) ] ~head_hash:(Some "h") in
  check (ok && Json_util.bool_default "ok" out false) "ok";
  let q = Cell_audit_commands.quarantine_update ~cell:(`Assoc [ ("id", `String "c"); ("status", `String "active"); ("audit", `Assoc []) ]) ~head_hash:(Some "h") in
  check (Json_util.string_default "status" q "" = "QUARANTINED") "quarantine";
  let h = Cell_audit_commands.head_update ~cell:(`Assoc [ ("id", `String "c"); ("audit", `Assoc []) ]) ~head_hash:(Some "h2") in
  let a = Option.get (Json_util.member "audit" h) in
  check (Json_util.string_default "head_hash" a "" = "h2") "head update";
  let d = Cell_audit_commands.audit_broken_detail ~chains:[ ("a", `Assoc [ ("ok", `Bool false); ("reason", `String "bad") ]) ] in
  check (match d with `Assoc f -> List.mem_assoc "chains" f | _ -> false) "detail";
  check (Cell_audit_commands.audit_broken_detail ~chains:[ ("a", `Assoc [ ("ok", `Bool true) ]) ] = `Assoc [ ("chains", `Assoc []) ]) "empty detail";
  check (Cell_audit_commands.audit_verify_exit false = 1) "exit"

let () = test_audit_commands (); print_endline "ok - cell audit commands"
