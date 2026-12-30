let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_audit_commands () =
  let all = Audit_commands.verify_all [ `Assoc [ ("ok", `Bool true) ]; `Assoc [ ("ok", `Bool true) ] ] in
  check (Json_util.bool_default "ok" all false) "all";
  let lines = [ "{\"actor\":\"a\"}"; "{\"actor\":\"b\"}" ] in
  check (List.length (Audit_commands.tail_filter ~agent:(Some "b") lines) = 1) "filter";
  let d = Filename.temp_file "agentctl-tail-" ".jsonl" in
  let oc = open_out d in List.iter (fun l -> output_string oc (l ^ "\n")) lines; close_out oc;
  check (List.length (Audit_commands.tail_lines ~path:d ~n:1 ~agent:None) = 1) "tail";
  Sys.remove d

let () = test_audit_commands (); print_endline "ok - audit commands"
