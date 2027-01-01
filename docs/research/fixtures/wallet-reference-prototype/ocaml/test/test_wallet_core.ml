open Wallet_core

let checks = ref 0
let note () = checks := !checks + 1
let ok cond label = if not cond then failwith ("FAIL: " ^ label); note ()
let expect err got label =
  ok (match got with Error e when e = err -> true | _ -> false) label

let usdc_test = "0x036cbd53842c5426634e7929541ec2318f3dcf7e"
let usdc_main = "0x833589fcd6edb6e08f4c7c32d4f71b54bda02913"
let allowed_network_assets = [ ("eip155:84532", usdc_test); ("eip155:8453", usdc_main) ]

let () =
  (match parse_positive_minor "1000000" with
   | Ok v -> ok (Int64.equal v 1_000_000L) "parse valid int"
   | Error _ -> ok false "valid parse rejected");
  List.iter (fun s -> expect Bad_amount_format (parse_positive_minor s) ("bad literal " ^ s))
    [ ""; "0"; "-5"; "+100"; "0100"; "10.5"; "1e6"; " 100"; "100 "; "NaN";
      "9999999999999999999" ];

  let a0 = { limit = 1000L; spent = 100L; reserved = 200L } in
  (match open_hold ~amount:50L a0 with
   | Ok a1 ->
       ok (a1.spent = 100L && a1.reserved = 250L) "open_hold only reserved";
       (match release_hold ~amount:50L a1 with
        | Ok a_rel -> ok (a_rel = a0) "release restores hold exactly"
        | Error _ -> ok false "valid release rejected")
   | Error _ -> ok false "open_hold in budget rejected");
  expect Budget_exceeded (open_hold ~amount:701L a0) "over limit rejected"

let () =
  let a0 = { limit = 1000L; spent = 100L; reserved = 200L } in
  (match settle_hold ~hold_amount:200L ~charged_amount:75L a0 with
   | Ok a ->
       ok (a.spent = 175L && a.reserved = 0L) "partial settle moves charge only to spent";
       ok (Int64.sub (Int64.sub a.limit a.spent) a.reserved = 825L) "unused 125 back to available (700->825)"
   | Error _ -> ok false "partial settle valid failed");
  expect Unknown_or_bad_hold (release_hold ~amount:201L a0) "over release rejected";
  expect Unknown_or_bad_hold (settle_hold ~hold_amount:200L ~charged_amount:201L a0) "charge > ceiling rejected";
  let edge = { limit = Int64.max_int; spent = Int64.sub Int64.max_int 100L; reserved = 50L } in
  expect Budget_exceeded (open_hold ~amount:51L edge) "int64 max boundary cannot wrap";
  (match open_hold ~amount:50L edge with
   | Ok a -> ok (Int64.equal a.reserved 100L) "exact boundary fit allowed"
   | Error _ -> ok false "boundary fit rejected")

let quote = {
  domain_v = 1; network = "eip155:84532"; asset_contract = usdc_test;
  decimals = 6; payer = "ab"; pay_to = "c";
  amount_min = 100_000L; max_fee_min = 10_000L;
  valid_after = 1_700_000_000L; valid_before = 1_700_000_600L;
  nonce_hex = String.make 64 'a';
}

let () =
  let q2 = { quote with payer = "a"; pay_to = "bc" } in
  ok (quote.payer ^ quote.pay_to = q2.payer ^ q2.pay_to) "plain concat collision precondition";
  (match quote_digest quote, quote_digest q2 with
   | Ok da, Ok db -> ok (not (String.equal da db)) "framed encoding separates colliding pairs"
   | _ -> ok false "quote digest failed");
  ok (String.equal
        (keccak256_hex "TransferWithAuthorization(address from,address to,uint256 value,uint256 validAfter,uint256 validBefore,bytes32 nonce)")
        "7c7c6cdb67a18743f49ec6fa9b35f50d52ed05cbed4cc592e13b44501c1a2267") "real EIP-3009 Keccak typehash";
  (match validate_ready_to_sign ~allowed_network_assets ~now_epoch:1_700_000_200L quote with
   | Ok () -> note () | Error _ -> ok false "valid quote rejected")

let () =
  expect Time_window_invalid
    (validate_ready_to_sign ~allowed_network_assets ~now_epoch:1_700_000_595L quote) "too close to expiry rejected";
  let allowed_wrong_chain = [ ("eip155:8453", usdc_main) ] in
  expect Invalid_asset
    (validate_ready_to_sign ~allowed_network_assets:allowed_wrong_chain ~now_epoch:1_700_000_200L quote) "wrong chain asset refused";

  let key = "DEMO_HUMAN_AUTHORITY_HMAC_SECRET_OUTSIDE_CORE" in
  let digest_a = (function Ok d -> d | Error _ -> assert false) (quote_digest quote) in
  let tag ~key digest =
    Digestif.SHA256.(to_hex (hmac_string ~key ("agentos.wallet.approval.v1" ^ String.make 1 '\x00' ^ digest)))
  in
  (match Approval.verify_ticket ~key ~digest:digest_a ~ticket_hex:(tag ~key digest_a) with
   | None -> ok false "real HMAC ticket rejected"
   | Some proof ->
       (match Core.admit_to_signing ~expected_digest:digest_a Core.Awaiting_human (Some proof) with
        | Ok Core.Signing -> note ()
        | _ -> ok false "matching proof failed to enter signing");
       expect Core.Approval_digest_mismatch
         (Core.admit_to_signing ~expected_digest:"other-digest" Core.Awaiting_human (Some proof))
         "proof for A cannot unlock different digest B");
  expect Core.Human_approval_required
    (Core.admit_to_signing ~expected_digest:digest_a Core.Awaiting_human None) "no-proof cannot sign pending human";
  (match Approval.verify_ticket ~key:"wrong-secret" ~digest:digest_a ~ticket_hex:(tag ~key digest_a) with
   | None -> note () | Some _ -> ok false "wrong secret accepted");

  Printf.printf "ALL VERIFIED OK (%d atomic assertions passed)\n" !checks
