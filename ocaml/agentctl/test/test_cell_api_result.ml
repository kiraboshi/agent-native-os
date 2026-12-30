let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_result () =
  let d = Cell_api_result.parse_output ~stdout:"{\"ok\":true,\"x\":1}" ~stderr:"" ~rc:0 in
  check (Json_util.bool_default "ok" d false) "parse";
  let d = Cell_api_result.parse_output ~stdout:"text" ~stderr:"" ~rc:1 in
  check (not (Json_util.bool_default "ok" d true)) "error";
  check (Cell_api_result.exception_error "x" |> Yojson.Safe.to_string |> String.length > 0) "exception";
  check (Cell_api_result.exit_code_of_result d = 1) "exit";
  check (Cell_api_result.text_preference ~stdout:"" ~stderr:"e" = "e") "text";
  check (Json_util.bool_default "ok" (Cell_api_result.normalize_result ~rc:0 (`Assoc [])) false) "normalize"

let () = test_result (); print_endline "ok - cell api result"
