let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_revoke () =
  check (Token_revoke_contract.token_cred_id "fbt_abc.def" = Some "abc") "cred";
  check (Token_revoke_contract.revoke_path "abc" = "/v1/tokens/abc") "path";
  check (Json_util.string_default "kind" Token_revoke_contract.reissue_audit "" = "operator_token") "audit";
  let ts = `Assoc [ ("a", `Assoc [ ("token", `String "fbt_abc.def") ]) ] in
  check (Token_revoke_contract.revoked_tokens ~tokens:ts ~leaked_creds:[ "abc" ] = [ ("a", "abc") ]) "revoked";
  check (Token_revoke_contract.rotate_timeout = 60.0) "timeout"

let () = test_revoke (); print_endline "ok - token revoke contract"
