let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_demo () =
  let r = Demo_evidence.make_report ~session:"session-98" ~started_at:"now" in
  let r = Demo_evidence.add_step r (Demo_evidence.step ~name:"verify" ~ts:"now" [ ("ok", `Bool true) ]) in
  let r = Demo_evidence.finish r ~finished_at:"end" ~evidence_dir:"/tmp/e" ~missing_evidence:[ "x" ] in
  let j = Demo_evidence.to_json r in
  check (not (Json_util.bool_default "ok" j true)) "missing makes fail";
  check (Demo_evidence.demo_url ~http_port:18765 = "http://127.0.0.1:18765/index.html") "url";
  check (List.length Demo_evidence.required_evidence = 4) "evidence";
  let v = Demo_evidence.evidence_collect_view ~session:"s" ~out:"/o" ~copied:[ "state.json" ] ~audit:(`Assoc [ ("ok", `Bool true) ]) in
  check (Json_util.bool_default "ok" v false) "collect"

let () = test_demo (); print_endline "ok - demo evidence"
