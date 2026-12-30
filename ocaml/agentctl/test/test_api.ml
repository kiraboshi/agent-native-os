let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let req action params =
  Api.request_of_json (`Assoc [ ("action", `String action); ("params", params) ])

let test_validation () =
  let r = req "status" (`Assoc []) in
  check (match Api.validation_error r with Error (`Assoc f) -> List.assoc_opt "error" f <> None | _ -> false) "missing id";
  let r = req "destroy" (`Assoc [ ("cell_id", `String "c-00000001") ]) in
  check (match Api.validation_error r with Error j -> Json_util.string_default "message" (Option.get (Json_util.member "error" j)) "" = "destroy needs --confirm c-00000001 (or --json --yes)" | _ -> false) "confirm";
  let r = req "exec" (`Assoc [ ("cell_id", `String "c-00000001") ]) in
  check (match Api.validation_error r with Error _ -> true | _ -> false) "exec";
  let r = req "prompt" (`Assoc [ ("cell_id", `String "c-00000001") ]) in
  check (match Api.validation_error r with Error _ -> true | _ -> false) "prompt";
  let r = req "prompt" (`Assoc [ ("text", `String "hi") ]) in
  check (Api.validation_error r = Ok ()) "prompt without id";
  let r = req "exec" (`Assoc [ ("command", `List [ `String "true" ]) ]) in
  check (Api.validation_error r = Ok ()) "exec without id";
  let r = req "list" (`Assoc []) in
  check (Api.validation_error r = Ok ()) "list ok";
  let r = req "bogus" (`Assoc []) in
  check (match Api.validation_error r with Error _ -> true | Ok () -> false) "unknown action";
  let r = req "provision" (`Assoc [ ("cell_id", `String "c-00000001") ]) in
  check (Api.validation_error r = Ok ()) "provision ok";
  let r = req "provision" (`Assoc [ ("cell_id", `String "c-00000001"); ("apply", `Bool true) ]) in
  check r.apply "apply parsed";
  let r = req "status" (`Assoc [ ("cell_id", `String "c-00000001"); ("interval", `Int 5); ("force", `Bool true); ("name", `String "x") ]) in
  check (r.interval = 5.0 && r.force && r.name = Some "x") "extra fields";
  let r = req "status" (`Assoc [ ("cell_id", `String "c-00000001"); ("force", `Int 1); ("yes", `String "x") ]) in
  check (r.force && r.yes) "truthy flags";
  let r = req "exec" (`Assoc [ ("command", `String "ab") ]) in
  check (r.command = [ "a"; "b" ]) "string command";
  let r = req "show" (`Assoc [ ("cell_id", `Int 123) ]) in
  check (r.cell_id = Some "123") "numeric id";
  let r = req "bootstrap" (`Assoc [ ("cell_id", `String "c-00000001"); ("only", `String "seed,register"); ("online_timeout", `Float 5.0); ("skip_online_wait", `Bool true) ]) in
  check (r.only = Some "seed,register") "bootstrap only";
  check (r.online_timeout = 5.0) "bootstrap timeout";
  check r.skip_online_wait "bootstrap skip wait";
  let r = req "bootstrap" (`Assoc [ ("cell_id", `String "c-00000001"); ("online_timeout", `Int 0) ]) in
  check (r.online_timeout = 60.0) "bootstrap zero timeout defaults";
  let r = req "bootstrap" (`Assoc [ ("cell_id", `String "c-00000001"); ("skip_online_wait", `Int 1) ]) in
  check r.skip_online_wait "bootstrap truthy skip wait"

let test_actions () =
  check (Api.dispatch_action (req "quota_show" (`Assoc [])) = Cli_dispatch.Quota) "quota";
  check (Api.dispatch_action (req "dsh_session" (`Assoc [])) = Cli_dispatch.Dsh (Some "session")) "dsh session";
  check (Api.dispatch_action (req "prompt" (`Assoc [])) = Cli_dispatch.Dsh (Some "prompt")) "prompt"

let test_envelopes () =
  let j = Api.normalize_result ~rc:0 ~out:"{\"id\":\"c-1\",\"status\":\"created\"}" ~err:"" in
  check (match j with `Assoc f -> List.assoc_opt "ok" f = Some (`Bool true) | _ -> false) "ok added";
  let j = Api.normalize_result ~rc:1 ~out:"{\"id\":\"c-1\"}" ~err:"" in
  check (match j with `Assoc f -> List.assoc_opt "ok" f = Some (`Bool false) | _ -> false) "error rc";
  let j = Api.normalize_result ~rc:0 ~out:"not-json" ~err:"" in
  check (match j with `Assoc f -> List.assoc_opt "raw" f = Some (`String "not-json") | _ -> false) "raw";
  let j = Api.normalize_result ~rc:0 ~out:"[]" ~err:"" in
  check (match j with `Assoc f -> List.assoc_opt "raw" f = Some (`String "[]") | _ -> false) "non-object";
  let j = Api.normalize_result ~rc:0 ~out:"  {\"ok\":true}  " ~err:"" in
  check (Json_util.bool_default "ok" j false) "trimmed";
  let j = Api.response (Some (`Int 7)) j in
  check (match j with `Assoc f -> List.assoc_opt "id" f = Some (`Int 7) | _ -> false) "response id";
  check (Api.line_of_response None j |> String.length > 0) "line"

let () =
  List.iter (fun (name, f) -> try f (); print_endline ("ok - " ^ name) with e -> Printf.eprintf "FAIL - %s: %s\n" name (Printexc.to_string e); exit 1)
    [ ("api validation", test_validation); ("api actions", test_actions); ("api envelopes", test_envelopes) ]
