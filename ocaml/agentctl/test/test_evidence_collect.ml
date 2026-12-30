let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_collect () =
  check (Evidence_collect.collect_dir ~evidence_dir:"/e" ~session:"s" ~timestamp:"2026" = "/e/collect-s-2026") "dir";
  check (List.length Evidence_collect.artifact_names = 4) "names";
  check (Evidence_collect.copied_names ~present:[ "state.json" ] = [ "state.json"; "latest-report.json"; "audit-verify.json" ]) "copied";
  let r = Evidence_collect.evidence_response ~ok:true ~session:"s" ~out:"/o" ~copied:[ "state.json" ] ~audit:(`Assoc []) in
  check (Json_util.bool_default "ok" r false) "response";
  check (Evidence_collect.exit_code ~ok:false = 1) "exit"

let () = test_collect (); print_endline "ok - evidence collect"
