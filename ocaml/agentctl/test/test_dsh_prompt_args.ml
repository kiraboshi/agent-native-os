let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_prompt_args () =
  check (Dsh_prompt_args.fallback_text ~text:None ~sub2:(Some "hello") ~sub:(Some "prompt") = Some "hello") "fallback";
  check (Dsh_prompt_args.fallback_text ~text:None ~sub2:(Some "c-1234abcd") ~sub:(Some "hello") = Some "hello") "cell id skipped";
  check (Dsh_prompt_args.fallback_text ~text:(Some "explicit") ~sub2:(Some "hello") ~sub:None = Some "explicit") "explicit";
  check (Dsh_prompt_args.default_mode None = "queue") "mode";
  check (Dsh_prompt_args.valid_mode "steer") "valid";
  check (Dsh_prompt_args.looks_like_cell_id "c-deadbeef") "cid";
  check (not (Dsh_prompt_args.looks_like_cell_id "prompt")) "not cid"

let () = test_prompt_args (); print_endline "ok - dsh prompt args"
