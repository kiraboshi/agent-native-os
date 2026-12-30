let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_paths () =
  check (List.length (Msgboard_paths.home_candidates "/h") = 2) "candidates";
  check (Msgboard_paths.is_home_path ~home:"/h" "/h/bin") "home";
  check (Msgboard_paths.stage_dir "/r" = "/r/cells/msgboard") "stage";
  check (Msgboard_paths.staged_marker "/r" = "/r/cells/msgboard/.staged") "marker";
  check (Msgboard_paths.msgboard_bin_env = "AGENTCTL_MSGBOARD_BIN") "env";
  check (Msgboard_paths.staged_dirs = [ "src"; "sp" ]) "dirs"

let () = test_paths (); print_endline "ok - msgboard paths"
