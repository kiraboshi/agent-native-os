let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_shared () =
  let s = Shared_vhost.status_view ~config:"/c" ~cells:[ "c-1" ] ~accounting:[] ~budgets:[] in
  check (Json_util.int_default "count" s 0 = 1) "count";
  let r = Shared_vhost.start_response ~already:false ~pid:42 ~config:"/c" in
  check (Json_util.int_default "pid" r 0 = 42) "start";
  let c = Shared_vhost.check_response ~missing:[ "x" ] ~prosody:None ~config:"/c" ~shared_dir:"/s" ~cells:[] in
  check (not (Json_util.bool_default "ok" c true)) "check";
  check (Shared_vhost.valid_sub "render") "sub";
  check (Shared_vhost.start_argv ~prosody:"p" ~config:"/c" = [ "p"; "--config"; "/c"; "-F" ]) "argv"

let () = test_shared (); print_endline "ok - shared vhost"
