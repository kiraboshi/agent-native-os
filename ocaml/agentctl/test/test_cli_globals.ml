let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_globals () =
  check (Cli_globals.effective_service_account ~cli:(Some "a") ~env:(Some "b") = Some "a") "cli";
  check (Cli_globals.effective_service_account ~cli:None ~env:(Some "b") = Some "b") "env";
  check (Cli_globals.valid_prompt_mode "steer") "mode";
  check (not (Cli_globals.valid_prompt_mode "other")) "bad mode";
  check (Cli_globals.default_prompt_mode = "queue") "default";
  check (Cli_globals.watch_interval ~value:"0" = 2.0) "interval";
  check (List.length Cli_globals.global_options = 5) "options";
  let p = Cli_globals.global_paths ~root:None ~runtime_dir:(Some "/r") ~host:None ~stage_dir:None in
  check (match p with `Assoc f -> List.mem_assoc "runtime_dir" f | _ -> false) "paths"

let () = test_globals (); print_endline "ok - cli globals"
