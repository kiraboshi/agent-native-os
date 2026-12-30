let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_actions () =
  check (Cell_api_actions.action_of_string "quota_show" = Some Cell_api_actions.Quota_show) "parse";
  check (Cell_api_actions.action_name Cell_api_actions.Doctor = "doctor") "name";
  check (not (Cell_api_actions.requires_cell_id Cell_api_actions.Prompt)) "requires";
  check (match Cell_api_actions.validate ~action:"bogus" ~cell_id:None ~text:None ~command:[] ~confirm:None ~yes:false with Error _ -> true | _ -> false) "unknown";
  check (match Cell_api_actions.validate ~action:"quota_show" ~cell_id:(Some "c") ~text:None ~command:[] ~confirm:None ~yes:false with Ok Cell_api_actions.Quota_show -> true | _ -> false) "valid";
  check (Cell_api_actions.provision_defaults ~apply:false ~check:false ~uninstall:false = (false, true, false)) "defaults";
  check (match Cell_api_actions.validate ~action:"prompt" ~cell_id:None ~text:(Some "hi") ~command:[] ~confirm:None ~yes:false with Ok Cell_api_actions.Prompt -> true | _ -> false) "prompt no id";
  check (List.length Cell_api_actions.all_names = 14) "names"

let () = test_actions (); print_endline "ok - cell api actions"
