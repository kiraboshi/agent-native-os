let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_persistence () =
  check (List.length Session_persistence.protected_session_files = 5) "files";
  check (Session_persistence.state_tmp_path "/s/state.json" = "/s/state.tmp") "tmp";
  check (Session_persistence.is_protected "state.json") "protected";
  check (not (Session_persistence.is_protected "logs")) "not protected";
  check (Session_persistence.should_chown_file ~name:"logs") "chown";
  check (not (Session_persistence.should_chown_file ~name:"audit.jsonl")) "skip";
  check (Session_persistence.should_chown_path ~service_account:true ~exists:true) "path"

let () = test_persistence (); print_endline "ok - session persistence"
