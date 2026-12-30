let check b msg = if not b then failwith msg

let () =
  check (Cli_dispatch.action_of_string "list" = Cli_dispatch.List) "list";
  check (Cli_dispatch.action_of_string "mirror" = Cli_dispatch.Mirror) "mirror";
  check (Cli_dispatch.action_of_string "quota" = Cli_dispatch.Quota) "quota";
  print_endline "ok - cli parse"
