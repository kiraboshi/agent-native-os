
let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_paths () =
  let root = Paths.resolve_host_root ~checkout_root:"/checkout" () in
  check (root = "/checkout" || Sys.getenv_opt "AGENTCTL_ROOT" <> None) "host root";
  check (Paths.resolve_runtime_dir ~root:"/r" () = "/r/runtime" || Sys.getenv_opt "AGENTCTL_RUNTIME" <> None) "runtime";
  check (Paths.assert_sun_len "/tmp/short.sock" = Ok ()) "sun len short";
  check (match Paths.assert_sun_len (String.make 108 'x') with Error _ -> true | _ -> false) "sun len long"

let test_alloc () =
  let p = Alloc.plan_for_index 0 in
  check (p.display_base = 120 && p.port_base = 19300 && p.quota = 19331) "plan 0";
  let p = Alloc.plan_for_index ~taken:[ 20000 ] 0 in
  check (p.uid = 20001) "uid skips taken";
  check (Alloc.alloc_index [ 0; 1 ] None = Ok 2) "lowest free index";
  check (match Alloc.alloc_index (List.init 100 Fun.id) None with Error _ -> true | _ -> false) "cap";
  let j = Alloc.to_json (Alloc.plan_for_index 2) in
  check (match j with `Assoc f -> List.assoc_opt "ports" f <> None | _ -> false) "plan json"

let test_spec () =
  let s = Spec.parse Spec.default_toml in
  check (Spec.validate s = []) "default spec";
  let bad = Spec.parse "version = 1\n[account]\ntier = \"nope\"\n" in
  check (List.exists (fun e -> String.contains e 't') (Spec.validate bad)) "bad tier";
  check (match Spec.parse_duration "8h" with Ok n -> n = 28800 | _ -> false) "duration";
  check (match Spec.parse_duration "-1h" with Error _ -> true | _ -> false) "negative duration";
  check (match Spec.parse_duration "0h" with Ok n -> n = 0 | _ -> false) "zero duration";
  check (Spec.to_json s |> Yojson.Safe.to_string |> String.length > 0) "spec json"

let test_canonical_json () =
  let j = `Assoc [ ("b", `Int 2); ("a", `String "x"); ("nested", `Assoc [ ("z", `Bool true); ("y", `List [ `Int 1; `Null ]) ]) ] in
  check (Json_util.canonical_json j = "{\"a\":\"x\",\"b\":2,\"nested\":{\"y\":[1,null],\"z\":true}}") "canonical";
  check (Audit.canonical_json j = Json_util.canonical_json j) "audit canonical"

let test_audit () =
  let d = Filename.temp_file "agentctl-audit-" ".jsonl" in
  Sys.remove d;
  let rec1 = `Assoc [ ("event", `String "cell.create"); ("seq", `Int 1); ("prev_hash", `String Audit.genesis_hash) ] in
  let j = match Audit.append_chain d rec1 with Ok j -> j | Error e -> fail "%s" e in
  let h = match j with `Assoc f -> (match List.assoc_opt "hash" f with Some (`String s) -> s | _ -> "") | _ -> "" in
  check (String.length h = 64) "hash";
  let v = Audit.verify_chain d in
  check (match v with `Assoc f -> List.assoc_opt "ok" f = Some (`Bool true) | _ -> false) "verify ok";
  Sys.remove d

let test_state () =
  let cell = `Assoc [ ("status", `String "active") ] in
  check (Cell_state.state_of_cell cell true Cell_state.empty_health = "active") "active";
  check (Cell_state.state_of_cell cell false Cell_state.empty_health = "DEGRADED") "degraded";
  let q = `Assoc [ ("status", `String "active"); ("audit", `Assoc [ ("verified", `Bool false) ]) ] in
  check (Cell_state.state_of_cell q true Cell_state.empty_health = "QUARANTINED") "quarantined"

let test_dispatch () =
  check (Cli_dispatch.action_of_string "status" = Cli_dispatch.Status) "action";
  check (Cli_dispatch.needs_cell_id Cli_dispatch.Status) "needs id";
  check (not (Cli_dispatch.needs_cell_id Cli_dispatch.List)) "no id";
  let j = Cli_dispatch.error_envelope "unknown_action" "unknown cell action: nope" in
  check (match j with `Assoc f -> List.assoc_opt "ok" f = Some (`Bool false) | _ -> false) "error envelope"


let test_list_and_status () =
  let root = Filename.temp_file "agentctl-root-" "" in
  Sys.remove root;
  Unix.mkdir root 0o700;
  let cdir = Filename.concat root "cells" in
  Unix.mkdir cdir 0o700;
  let one = Filename.concat cdir "c-00000001" in
  Unix.mkdir one 0o700;
  let cell = `Assoc [ ("id", `String "c-00000001"); ("tier", `String "same-uid"); ("status", `String "created"); ("port_base", `Int 19300); ("display_base", `Int 120); ("ports", `Assoc []); ("xmpp", `Assoc [ ("domain", `String "c-00000001.cells.local") ]); ("mirror", `Assoc [ ("integrity", `String "best-effort") ]) ] in
  let p = Filename.concat one "cell.json" in
  Yojson.Safe.to_file p cell;
  let listed = Cell_state.list_from_root root in
  check (match listed with `Assoc f -> (match List.assoc_opt "cells" f with Some (`List [ _ ]) -> true | _ -> false) | _ -> false) "list";
  let live = `Assoc [ ("dsh_pid", `Null); ("prosody_pid", `Null); ("msgboard_pid", `Null) ] in
  let v = Cell_state.status_view ~cell_id:"c-00000001" ~cell ~live ~health:Cell_state.empty_health in
  check (match v with `Assoc f -> List.assoc_opt "state" f = Some (`String "created") | _ -> false) "status";
  let rc = Sys.command (Printf.sprintf "rm -rf %s" (Filename.quote root)) in
  check (rc = 0) "cleanup"

let () =
  List.iter (fun (name, f) -> try f (); print_endline ("ok - " ^ name) with e -> Printf.eprintf "FAIL - %s: %s\n" name (Printexc.to_string e); exit 1)
    [ ("paths", test_paths); ("allocation", test_alloc); ("spec", test_spec); ("canonical json", test_canonical_json); ("audit", test_audit); ("cell state", test_state); ("list and status", test_list_and_status); ("dispatch", test_dispatch) ]
