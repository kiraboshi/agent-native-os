(** P2 bounded approval prompt timeout helpers. *)

let timeout_for ~expires_at ~now = max 5.0 (min (expires_at -. now) 600.0)

let expired ~expires_at ~now = expires_at <= now

let remaining ~expires_at ~now = max 0.0 (expires_at -. now)
