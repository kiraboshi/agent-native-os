let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_tokens () =
  check (Msgboard_tokens_contract.operator_token_path ~cell_dir:"/c" = "/c/comms/msgboard/board-data/operator.token") "operator";
  check (Msgboard_tokens_contract.agent_tokens_path ~cell_dir:"/c" = "/c/comms/msgboard/agent-tokens.json") "agents";
  check (Msgboard_tokens_contract.existing_token ~tokens:(`Assoc [ ("a", `Assoc [ ("token", `String "t") ]) ]) ~agent:"a" = Some "t") "existing";
  let b = Msgboard_tokens_contract.invite_body ~cell_id:"c" ~agent_name:"a" in
  check (Json_util.string_default "kind" b "" = "agent") "invite";
  let t = Msgboard_tokens_contract.add_token ~tokens:(`Assoc []) ~agent_name:"a" ~record:(Msgboard_tokens_contract.token_record ~token:"t" ~principal:None ~issued_at:"now") in
  check (Msgboard_tokens_contract.existing_token ~tokens:t ~agent:"a" = Some "t") "add";
  check (Msgboard_tokens_contract.token_join_sequence = [ "invite"; "join"; "store" ]) "sequence"

let () = test_tokens (); print_endline "ok - msgboard tokens contract"
