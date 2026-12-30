(** Pure mirror-lag throttle state contracts. *)

let max_records = 10_000
let max_bytes = 256 * 1024 * 1024

let state ~records ~bytes =
  `Assoc
    [
      ("records", `Int records);
      ("bytes", `Int bytes);
      ("throttled", `Bool (records > max_records || bytes > max_bytes));
      ("max_records", `Int max_records);
      ("max_bytes", `Int max_bytes);
    ]

let throttled ~records ~bytes = records > max_records || bytes > max_bytes
let audit_detail ~records ~bytes = state ~records ~bytes
let lag_from_sequences seqs =
  match List.sort compare seqs with
  | [] -> 0
  | xs -> max 0 (List.nth xs (List.length xs - 1) - List.length xs)
