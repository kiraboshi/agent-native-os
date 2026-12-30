(** Pure cell API response-wrapping contracts. *)

let parse_output ~stdout ~stderr ~rc =
  let text = if String.trim stdout <> "" then String.trim stdout else String.trim stderr in
  let d = if text = "" then `Assoc [ ("ok", `Bool (rc = 0)) ] else match Yojson.Safe.from_string text with j -> j | exception Yojson.Json_error _ -> `Assoc [ ("ok", `Bool false); ("raw", `String text) ] in
  let d = if rc <> 0 && Json_util.member "ok" d <> Some (`Bool false) then `Assoc [ ("ok", `Bool false); ("error", `Assoc [ ("code", `String "cell_error"); ("message", `String (if text <> "" then text else Printf.sprintf "rc=%d" rc)) ]) ] else d in
  if Json_util.member "ok" d = None then `Assoc (("ok", `Bool (rc = 0)) :: (match d with `Assoc f -> f | _ -> [])) else d

let exception_error message = `Assoc [ ("ok", `Bool false); ("error", `Assoc [ ("code", `String "cell_error"); ("message", `String message) ]) ]
let exit_code_of_result d = if Json_util.bool_default "ok" d false then 0 else 1
let text_preference ~stdout ~stderr = if String.trim stdout <> "" then String.trim stdout else String.trim stderr
let normalize_result ~rc d = if rc <> 0 && Json_util.member "ok" d <> Some (`Bool false) then `Assoc [ ("ok", `Bool false); ("error", `Assoc [ ("code", `String "cell_error"); ("message", `String (Printf.sprintf "rc=%d" rc)) ]) ] else if Json_util.member "ok" d = None then `Assoc (("ok", `Bool (rc = 0)) :: (match d with `Assoc f -> f | _ -> [])) else d
