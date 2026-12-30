let check b msg = if not b then failwith msg
let () =
  check (Approval_process_service.prompt_result ~returncode:0 = Some true) "yes";
  check (Approval_process_service.prompt_result ~returncode:1 = Some false) "no";
  check (Approval_process_service.run ~argv:[] ~env:[] ~timeout:0.0 = None) "timeout";
  print_endline "ok - approval process service"
