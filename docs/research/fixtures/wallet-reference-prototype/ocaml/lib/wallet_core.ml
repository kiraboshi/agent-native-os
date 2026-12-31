type failure =
  | Bad_amount_format | Invalid_network | Invalid_asset | Negative_number
  | Zero_amount | Time_window_invalid | Budget_exceeded
  | Nonce_format_invalid | Bad_decimals | Unknown_or_bad_hold

type account = { limit : int64; spent : int64; reserved : int64 }

type quote = {
  domain_v : int;          (* fixed binary format version, must equal 1 *)
  network : string;         (* canonical CAIP-2, e.g. "eip155:84532" *)
  asset_contract : string;  (* canonical lowercase contract address or mint *)
  decimals : int;           (* 0..255, six for USDC *)
  payer : string;           (* canonical payer address *)
  pay_to : string;          (* exact beneficiary address *)
  amount_min : int64;       (* atomic units, strictly positive *)
  max_fee_min : int64;      (* fee ceiling atomic units, non-negative *)
  valid_after : int64;      (* epoch seconds, >= 0 *)
  valid_before : int64;     (* epoch seconds, strictly > valid_after *)
  nonce_hex : string;       (* 64 lowercase hex chars = 32 random bytes *)
}

let is_lower_hex len s =
  String.length s = len
  && String.for_all (fun c -> (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) s

let parse_positive_minor (s : string) : (int64, failure) result =
  let n = String.length s in
  if n = 0 || n > 18 || s.[0] < '1' || s.[0] > '9'
     || not (String.for_all (fun c -> c >= '0' && c <= '9') s)
  then Error Bad_amount_format
  else
    (* Largest representable input is 999_999_999_999_999_999L (< Int64.max_int ~9.223e18),
       so acc * 10 + digit is provably below Int64.max_int on every iteration. *)
    let acc = ref 0L in
    String.iter (fun c ->
      acc := Int64.add (Int64.mul !acc 10L) (Int64.of_int (Char.code c - 48))) s;
    Ok !acc

let account_sane (a : account) : bool =
  a.limit >= 0L && a.spent >= 0L && a.reserved >= 0L
  && a.spent <= a.limit && a.reserved <= Int64.sub a.limit a.spent

let open_hold ~amount (a : account) : (account, failure) result =
  if amount < 0L || a.limit < 0L then Error Negative_number
  else if amount = 0L then Error Zero_amount
  else if not (account_sane a) then Error Budget_exceeded
  else
    let available = Int64.sub (Int64.sub a.limit a.spent) a.reserved in
    if amount > available then Error Budget_exceeded
    else Ok { a with reserved = Int64.add a.reserved amount }

(* release_hold returns the exact `amount` hold back to available budget. *)
let release_hold ~amount (a : account) : (account, failure) result =
  if amount <= 0L || a.reserved < amount then Error Unknown_or_bad_hold
  else Ok { a with reserved = Int64.sub a.reserved amount }

(* settle_hold closes a full `hold_amount` reservation:
   - `charged_amount` is moved from reserved into spent,
   - any unused portion (hold_amount - charged_amount) returns to available budget
     automatically because `reserved` drops by the entire `hold_amount` while `spent`
     only increases by `charged_amount`. Used by `upto` / metered payment ceilings! *)
let settle_hold ~hold_amount ~charged_amount (a : account) : (account, failure) result =
  if hold_amount <= 0L || charged_amount < 0L
     || charged_amount > hold_amount || hold_amount > a.reserved then
    Error Unknown_or_bad_hold
  else
    (* Since spent + reserved <= limit <= max_int64 and charged <= hold <= reserved,
       new_spent = spent + charged <= spent + reserved <= limit: addition is non-overflowing. *)
    Ok { a with spent = Int64.add a.spent charged_amount;
               reserved = Int64.sub a.reserved hold_amount }

let validate_ready_to_sign ~allowed_network_assets ~now_epoch (q : quote) : (unit, failure) result =
  let allowed = List.exists (fun (n, c) ->
    String.equal n q.network && String.equal c q.asset_contract) allowed_network_assets
  in
  if q.domain_v <> 1 then Error Negative_number
  else if not (List.mem q.network [ "eip155:8453"; "eip155:84532" ]) then Error Invalid_network
  else if not allowed then Error Invalid_asset
  else if q.decimals < 0 || q.decimals > 255 then Error Bad_decimals
  else if not (is_lower_hex 64 q.nonce_hex) then Error Nonce_format_invalid
  else if q.amount_min <= 0L || q.max_fee_min < 0L
          || q.valid_after < 0L || q.valid_before <= q.valid_after then Error Time_window_invalid
  else if now_epoch <= q.valid_after || now_epoch >= q.valid_before then Error Time_window_invalid
  else if Int64.sub q.valid_before now_epoch <= 10L then Error Time_window_invalid
  else if q.max_fee_min > Int64.sub Int64.max_int q.amount_min then Error Negative_number
  else Ok ()

let be_u64_bounded (x : int64) : string =
  if x < 0L then invalid_arg "be_u64_bounded: negative input";
  let b = Bytes.make 8 '\x00' in
  for i = 0 to 7 do
    let shift = 56 - (8 * i) in
    Bytes.set b i (Char.chr Int64.(to_int (logand (shift_right_logical x shift) 255L)))
  done;
  Bytes.to_string b

let be_u32_len (n : int) : string =
  if n < 0 || n > 1_048_576 then invalid_arg "be_u32_len: field exceeds max field bytes";
  let b = Bytes.make 4 '\x00' in
  for i = 0 to 3 do
    Bytes.set b i (Char.chr ((n lsr (24 - (8 * i))) land 255))
  done;
  Bytes.to_string b

let frame (s : string) : string = be_u32_len (String.length s) ^ s

let encode_quote (q : quote) : (string, failure) result =
  if q.amount_min < 0L || q.max_fee_min < 0L || q.valid_after < 0L
     || q.valid_before < 0L || q.domain_v < 0 || q.decimals < 0 then Error Negative_number
  else
    let parts = [
      frame "agent-native-os.wallet.quote.v1";
      be_u64_bounded (Int64.of_int q.domain_v);
      frame q.network; frame q.asset_contract; be_u64_bounded (Int64.of_int q.decimals);
      frame q.payer; frame q.pay_to;
      be_u64_bounded q.amount_min; be_u64_bounded q.max_fee_min;
      be_u64_bounded q.valid_after; be_u64_bounded q.valid_before;
      frame q.nonce_hex;
    ] in
    Ok (String.concat "" parts)

let sha256_hex b = Digestif.SHA256.(to_hex (digest_string b))
let keccak256_hex b = Digestif.KECCAK_256.(to_hex (digest_string b))
let quote_digest q = Result.map sha256_hex (encode_quote q)
