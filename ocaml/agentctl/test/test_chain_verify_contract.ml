let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_verify () =
  let m = Chain_verify_contract.mirror_missing "/m" in
  check (Json_util.bool_default "ok" m false) "missing";
  let c = Chain_verify_contract.chain_missing "/c" in
  check (not (Json_util.bool_default "ok" c true)) "missing chain";
  check (Chain_verify_contract.verify_mirror_lines ~path:"/m" [] |> fun j -> Json_util.bool_default "ok" j false) "empty mirror";
  check (Chain_verify_contract.verify_chain_lines ~path:"/c" [] |> fun j -> Json_util.bool_default "ok" j false) "empty chain";
  check (Chain_verify_contract.mirror_hash_field = "mirror_hash") "hash";
  check (Chain_verify_contract.chain_seq_field = "seq") "seq"

let () = test_verify (); print_endline "ok - chain verify contract"
