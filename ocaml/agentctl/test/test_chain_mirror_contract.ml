let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_chain () =
  check (Chain_mirror_contract.chain_path ~cell_dir:"/c" ~rel:"a.jsonl" = "/c/a.jsonl") "path";
  check (Chain_mirror_contract.next_seq 2 = 3) "seq";
  let r = Chain_mirror_contract.chain_record_hashed ~seq:0 ~ts:"t" ~record:[ ("action", `String "a") ] ~prev_hash:"" in
  check (Json_util.member "hash" r <> None) "hash";
  check (Chain_mirror_contract.mirror_dir ~runtime:"/r" = "/r/cells/mirror") "mirror";
  check (Chain_mirror_contract.mirror_spool_path ~cell_dir:"/c" ~seq:2 = "/c/mirror/spool/2.json") "spool";
  check (Chain_mirror_contract.mirror_chain_mode = 0o600) "mode"

let () = test_chain (); print_endline "ok - chain mirror contract"
