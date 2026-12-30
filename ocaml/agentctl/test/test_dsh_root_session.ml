let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_root_session () =
  let c = `Assoc [ ("id", `String "c"); ("dsh", `Assoc []) ] in
  check (Dsh_root_session.root_session_id c = None) "none";
  let c2 = Dsh_root_session.set_root_session_id ~cell:c ~session_id:"s" in
  check (Dsh_root_session.root_session_id c2 = Some "s") "set";
  check (Dsh_root_session.session_id_of_value (`Assoc [ ("sessionId", `String "s") ]) = Ok "s") "value";
  check (match Dsh_root_session.session_id_of_value (`Assoc []) with Error _ -> true | _ -> false) "error";
  check (Dsh_root_session.token_source_logs = [ "dsh.log"; "supervisor.log" ]) "logs";
  check (Dsh_root_session.token_missing |> String.length > 0) "missing"

let () = test_root_session (); print_endline "ok - dsh root session"
