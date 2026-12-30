let fail fmt = Printf.ksprintf failwith fmt
let check b msg = if not b then fail "%s" msg

let test_create () =
  let s = Spec.parse Spec.default_toml in
  let p = Alloc.plan_for_index 0 in
  let c = Cell_record.make ~cell_id:"c-00000001" ~root:"/tmp/c" ~created_at:Cell_record.now ~euid:1000 ~egid:1000 s p in
  check (Json_util.string_default "tier" c "" = "same-uid") "tier";
  check (Json_util.int_default "uid" c 0 = 1000) "uid";
  check (Json_util.string_default "service_account" c "x" = "x") "null service";
  check (match Json_util.member "xmpp" c with Some x -> Json_util.string_default "domain" x "" = "c-00000001.cells.local" | _ -> false) "domain";
  check (match Json_util.member "ports" c with Some x -> Json_util.int_default "quota" x 0 = 19331 | _ -> false) "ports";
  check (Json_util.string_default "spec_digest" c "" <> "") "digest"

let test_apply () =
  let s = Spec.parse "version = 1\n[account]\ntier = \"service-account\"\n[resources]\npids_max = 100\n[network]\npolicy = \"none\"\n[dsh]\ntokens_per_hour = 42\n[lifecycle]\nttl = \"2h\"\nlease = \"30m\"\n" in
  let p = Alloc.plan_for_index 3 in
  let base = `Assoc [ ("id", `String "c-00000003"); ("dsh", `Assoc [ ("profile", `String "cell") ]) ] in
  let c = Cell_record.apply_spec ~cell_id:"c-00000003" ~euid:1000 ~egid:1000 base s p in
  check (Json_util.string_default "tier" c "" = "service-account") "tier";
  check (Json_util.int_default "uid" c 0 = p.uid) "uid";
  check (Json_util.string_default "service_account" c "" = "agentctl-cell-c-00000003") "account";
  check (match Json_util.member "network" c with Some n -> Json_util.string_default "policy" n "" = "none" | _ -> false) "network";
  check (match Json_util.member "quota" c with Some q -> Json_util.int_default "tokens_per_hour" q 0 = 42 | _ -> false) "quota"

let test_snapshot () =
  let j = Cell_record.snapshot_meta ~snapshot_id:"s-1" ~cell:"c-1" ~ts:Cell_record.now ~audit_ok:true ~audit_head:(Some "abc") ~subdirs:3 in
  check (Json_util.bool_default "audit_ok" j false) "audit";
  check (Json_util.int_default "subdirs" j 0 = 3) "subdirs"

let () =
  List.iter (fun (name, f) -> try f (); print_endline ("ok - " ^ name) with e -> Printf.eprintf "FAIL - %s: %s\n" name (Printexc.to_string e); exit 1)
    [ ("cell record", test_create); ("apply spec", test_apply); ("snapshot", test_snapshot) ]
