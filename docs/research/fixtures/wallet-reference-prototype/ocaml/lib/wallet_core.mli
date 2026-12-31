type failure =
  | Bad_amount_format | Invalid_network | Invalid_asset | Negative_number
  | Zero_amount | Time_window_invalid | Budget_exceeded
  | Nonce_format_invalid | Bad_decimals | Unknown_or_bad_hold

type account = { limit : int64; spent : int64; reserved : int64 }

type quote = {
  domain_v : int;
  network : string;
  asset_contract : string;
  decimals : int;
  payer : string;
  pay_to : string;
  amount_min : int64;
  max_fee_min : int64;
  valid_after : int64;
  valid_before : int64;
  nonce_hex : string;
}

val parse_positive_minor : string -> (int64, failure) result
val open_hold : amount:int64 -> account -> (account, failure) result
val release_hold : amount:int64 -> account -> (account, failure) result

val settle_hold :
  hold_amount:int64 -> charged_amount:int64 -> account ->
  (account, failure) result

val validate_ready_to_sign :
  allowed_network_assets:(string * string) list ->
  now_epoch:int64 ->
  quote -> (unit, failure) result

val encode_quote : quote -> (string, failure) result
val keccak256_hex : string -> string
val sha256_hex : string -> string
val quote_digest : quote -> (string, failure) result
