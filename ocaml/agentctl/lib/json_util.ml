(** JSON helpers for stable command and API envelopes. *)

let assoc = function `Assoc f -> f | _ -> []
let member k j = List.assoc_opt k (assoc j)

let string_opt k j =
  match member k j with Some (`String s) -> Some s | _ -> None

let int_opt k j =
  match member k j with Some (`Int i) -> Some i | _ -> None

let bool_default k j default =
  match member k j with Some (`Bool b) -> b | _ -> default

let string_default k j default =
  match member k j with Some (`String s) -> s | _ -> default

let int_default k j default =
  match member k j with Some (`Int i) -> i | _ -> default

let list_default k j =
  match member k j with Some (`List xs) -> xs | _ -> []

let has_ok j = match member "ok" j with Some (`Bool b) -> Some b | _ -> None

let error code message : Yojson.Safe.t =
  `Assoc [ ("ok", `Bool false); ("error", `Assoc [ ("code", `String code); ("message", `String message) ]) ]

let with_ok ok (j : Yojson.Safe.t) : Yojson.Safe.t =
  match j with
  | `Assoc f when List.mem_assoc "ok" f -> j
  | `Assoc f -> `Assoc (("ok", `Bool ok) :: f)
  | _ -> `Assoc [ ("ok", `Bool ok) ]
