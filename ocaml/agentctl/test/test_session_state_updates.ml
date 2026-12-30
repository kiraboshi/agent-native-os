let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_updates () =
  let s = `Assoc [ ("id", `String "s"); ("pids", `Assoc []) ] in
  let s = Session_state_updates.set_pid "xvfb" 10 s in
  let p = Session_state_updates.pids_list s in
  check (match List.assoc_opt "xvfb" p with Some (`Int 10) -> true | _ -> false) "pid";
  check (Json_util.string_default "status" (Session_state_updates.running s) "" = "running") "status";
  check (Json_util.bool_default "atspi" (Session_state_updates.set_atspi true s) false) "atspi";
  check (Json_util.string_default "cua_mode" (Session_state_updates.set_cua_mode "bounded" s) "" = "bounded") "cua";
  check (Json_util.int_default "cua_window_id" (Session_state_updates.set_cua_window_id 3 s) 0 = 3) "window"

let () = test_updates (); print_endline "ok - session state updates"
