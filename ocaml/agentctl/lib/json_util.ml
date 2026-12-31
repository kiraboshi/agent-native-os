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

let round3 x = Float.round (x *. 1000.0) /. 1000.0

let iso_of_time t =
  let tm = Unix.localtime t in
  let g = Unix.gmtime t in
  let days l g = (l.Unix.tm_year - g.Unix.tm_year) * 365 + (l.Unix.tm_yday - g.Unix.tm_yday) in
  let offset = days tm g * 86400 + (tm.Unix.tm_hour - g.Unix.tm_hour) * 3600 + (tm.Unix.tm_min - g.Unix.tm_min) * 60 + (tm.Unix.tm_sec - g.Unix.tm_sec) in
  let sign = if offset >= 0 then "+" else "-" in
  let a = abs offset in
  Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02d%s%02d%02d"
    (tm.tm_year + 1900) (tm.tm_mon + 1) tm.tm_mday
    tm.tm_hour tm.tm_min tm.tm_sec sign (a / 3600) (a mod 3600 / 60)

let now_iso () = iso_of_time (Unix.time ())

let rec canonical_json (j : Yojson.Safe.t) : string =
  match j with
  | `Assoc fields ->
      let fields = List.sort (fun (a, _) (b, _) -> String.compare a b) fields in
      "{" ^ String.concat "," (List.map (fun (k, v) -> Yojson.Safe.to_string (`String k) ^ ":" ^ canonical_json v) fields) ^ "}"
  | `List xs -> "[" ^ String.concat "," (List.map canonical_json xs) ^ "]"
  | `String s -> Yojson.Safe.to_string (`String s)
  | `Int i -> string_of_int i
  | `Intlit s -> s
  | `Float f -> Yojson.Safe.to_string (`Float f)
  | `Bool b -> if b then "true" else "false"
  | `Null -> "null"

let sorted_json (j : Yojson.Safe.t) : string =
  let rec go = function
    | `Assoc fields ->
        let fields = List.sort (fun (a, _) (b, _) -> String.compare a b) fields in
        "{" ^ String.concat ", " (List.map (fun (k, v) -> Yojson.Safe.to_string (`String k) ^ ": " ^ go v) fields) ^ "}"
    | `List xs -> "[" ^ String.concat ", " (List.map go xs) ^ "]"
    | other -> Yojson.Safe.to_string other
  in
  go j

(** Python json.dumps(obj, indent=2, sort_keys=True) style (no trailing newline). *)
let py_pretty_sorted (j : Yojson.Safe.t) : string =
  let rec go indent = function
    | `Assoc [] -> "{}"
    | `Assoc fields ->
        let fields = List.sort (fun (a, _) (b, _) -> String.compare a b) fields in
        let pad = String.make (indent + 2) ' ' in
        "{\n" ^ String.concat ",\n" (List.map (fun (k, v) -> pad ^ Yojson.Safe.to_string (`String k) ^ ": " ^ go (indent + 2) v) fields) ^ "\n" ^ String.make indent ' ' ^ "}"
    | `List [] -> "[]"
    | `List xs ->
        let pad = String.make (indent + 2) ' ' in
        "[\n" ^ String.concat ",\n" (List.map (fun v -> pad ^ go (indent + 2) v) xs) ^ "\n" ^ String.make indent ' ' ^ "]"
    | `String s -> Yojson.Safe.to_string (`String s)
    | `Int i -> string_of_int i
    | `Intlit s -> s
    | `Float f -> Yojson.Safe.to_string (`Float f)
    | `Bool b -> if b then "true" else "false"
    | `Null -> "null"
  in
  go 0 j

(** Python json.dumps(obj, indent=2) style keeping insertion order. *)
let py_pretty (j : Yojson.Safe.t) : string =
  let rec go indent = function
    | `Assoc [] -> "{}"
    | `Assoc fields ->
        let pad = String.make (indent + 2) ' ' in
        "{\n" ^ String.concat ",\n" (List.map (fun (k, v) -> pad ^ Yojson.Safe.to_string (`String k) ^ ": " ^ go (indent + 2) v) fields) ^ "\n" ^ String.make indent ' ' ^ "}"
    | `List [] -> "[]"
    | `List xs ->
        let pad = String.make (indent + 2) ' ' in
        "[\n" ^ String.concat ",\n" (List.map (fun v -> pad ^ go (indent + 2) v) xs) ^ "\n" ^ String.make indent ' ' ^ "]"
    | `String s -> Yojson.Safe.to_string (`String s)
    | `Int i -> string_of_int i
    | `Intlit s -> s
    | `Float f -> Yojson.Safe.to_string (`Float f)
    | `Bool b -> if b then "true" else "false"
    | `Null -> "null"
  in
  go 0 j
