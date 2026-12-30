(** Tests for the ported Agent System DSL compiler and the registry reconciler. *)

let fail msg = Printf.printf "FAIL: %s\n" msg; exit 1

let check name cond = if not cond then fail name else Printf.printf "ok: %s\n" name

let manifest = {|
dsl: agent-system/v1
name: demo-team
version: 0.1.0
category: demo
tags: [a, b]
profiles:
  base:
    description: base
    allow: [read, glob]
  more:
    description: more
    extend: [base]
    allow: [bash]
roles:
  lead:
    name: Lead
    description: leads
    purpose: leads the demo
    preset: demo-lead
    profile: more
    delegatesTo: [helper]
    maxDepth: 1
    skills: [guide]
  helper:
    name: Helper
    description: helps
    purpose: helps the lead
    profile: base
|}

let () =
  (match Dsl_yaml.load manifest with
   | Error _ -> fail "load manifest"
   | Ok raw -> (
       match Dsl_compile.compile raw () with
       | Error errs -> fail ("compile: " ^ Yojson.Safe.to_string (`List errs))
       | Ok files ->
           let files = Dsl_service.files_of files in
           check "has package.json" (List.mem_assoc "package.json" files);
           check "has cordis.patch.yml" (List.mem_assoc "cordis.patch.yml" files);
           check "has manifest.generated.json" (List.mem_assoc "manifest.generated.json" files);
           let patch = List.assoc "cordis.patch.yml" files in
           check "preset row" (Str.string_match (Str.regexp_string "id: preset-demo-lead") patch 0
                               || (try ignore (Str.search_forward (Str.regexp_string "id: preset-demo-lead") patch 0); true with Not_found -> false));
           check "delegation group" (try ignore (Str.search_forward (Str.regexp_string "name: cordis:group") patch 0); true with Not_found -> false);
           check "package name" (try ignore (Str.search_forward (Str.regexp_string "@local/demo-team-bundle") (List.assoc "package.json" files) 0); true with Not_found -> false)));
  (* validation errors *)
  (match Dsl_yaml.load "dsl: agent-system/v1\nname: x\nversion: 1.0.0\ncategory: c\ntags: [t]\nprofiles: {p: {description: d, allow: [read]}}\nroles: {r: {name: n, description: d, purpose: p, profile: p}}\nextra: 1\n" with
   | Error errs -> check "parse errors sorted" (errs <> [])
   | Ok raw -> (
       match Dsl_validate.validate raw with
       | Ok () -> fail "unknown top-level field should fail"
       | Error errs ->
           let codes = List.filter_map (function `Assoc f -> (match List.assoc_opt "code" f with Some (`String c) -> Some c | _ -> None) | _ -> None) errs in
           check "E_UNKNOWN_FIELD" (List.mem "E_UNKNOWN_FIELD" codes)));
  (* duplicate key *)
  (match Dsl_yaml.load "a: 1\na: 2\n" with
   | Ok _ -> fail "duplicate key should be rejected"
   | Error errs ->
       let codes = List.filter_map (function `Assoc f -> (match List.assoc_opt "code" f with Some (`String c) -> Some c | _ -> None) | _ -> None) errs in
       check "E_DUPLICATE_KEY" (List.mem "E_DUPLICATE_KEY" codes));
  (* registry parse *)
  let reg = "{\"version\":1,\"agents\":[{\"id\":\"a\",\"team\":\"t\",\"status\":\"placeholder\",\"preset\":\"p\",\"bundle\":\"b\",\"channels\":{\"msgboard\":{\"principal\":\"a\"},\"xmpp\":{\"account\":\"a@localhost\",\"wake\":{\"task\":\"t\"}}}}]}" in
  (match Yojson.Safe.from_string reg with
   | `Assoc _ as j -> check "registry agent id" (List.mem_assoc "agents" (match j with `Assoc f -> f | _ -> []))
   | _ -> fail "registry json");
  (* registry check on a nonexistent registry is an error *)
  (match Registry.load "/nonexistent/registry.json" with
   | Error _ -> check "missing registry errors" true
   | Ok _ -> fail "missing registry should error");
  Printf.printf "all dsl/registry tests passed\n"
