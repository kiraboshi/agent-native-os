(** Conformance: given a change, does it conform to the governance of its
    scope?

    Port of rulings' src/lib/conform.mjs (buildChange, scopeForPaths,
    conform, formatVerdict). *)

open Util
open Scope

type finding = {
  item : string;
  scope : string option;
  rule : string option;
  outcome : string;             (* conforms | violates | needs_decision | excepted *)
  kind : string option;
  message : string option;
  question : string option;
  reason : string option;
  errors : string list;
  predicate : string option;
  evidence : string option;
  exception_ : string option;
}

type overridden = { item : string; by : string option }

type verdict = {
  scope : string;
  scope_chain : string list;
  base : string;
  head : string;
  head_sha : string;
  change_class : string option;
  surfaces : string list;
  changed_files : string list;
  result : string;              (* conforms | conforms_with_obligations | needs_human_decision | blocked | error *)
  error : string option;
  findings : finding list;
  obligations : string list;
  overridden : overridden list;
}

type options = {
  scope : string option;
  base : string option;
  head : string option;
  change_class : string option;
  run_checks : bool;
  timeout_ms : int option;
  project_root : string option;
}

let default_options = { scope = None; base = None; head = None; change_class = None; run_checks = true; timeout_ms = None; project_root = None }

let exit_code (v : verdict) : int = match v.result with "blocked" -> 1 | "error" -> 2 | _ -> 0

(* ---------- change construction ---------- *)

let build_change (root : string) (base : string option) (head : string option) : Rules.change =
  let root = if Filename.is_relative root then Filename.concat (Sys.getcwd ()) root else root in
  let head_rev = match head with Some h -> h | None -> "WORKTREE" in
  let base_rev =
    match base with
    | Some b -> b
    | None -> (
        match git_out ~root [ "merge-base"; "HEAD"; "origin/main" ] with
        | Ok s -> trim s
        | Error _ -> (
            match git_out ~root [ "rev-parse"; "HEAD~1" ] with
            | Ok s -> trim s
            | Error _ -> ( match git_out ~root [ "rev-list"; "--max-parents=0"; "HEAD" ] with Ok s -> trim s | Error _ -> "HEAD")))
  in
  let diff_args = match head with Some h -> [ base_rev; h ] | None -> [ base_rev ] in
  let names =
    match git_out ~root ([ "diff"; "--name-only" ] @ diff_args) with
    | Ok s -> split_lines s |> List.map trim |> List.filter (fun x -> x <> "")
    | Error _ -> []
  in
  let files =
    List.map
      (fun p ->
        let diff = match git_out ~root ([ "diff"; "-U0" ] @ diff_args @ [ "--"; p ]) with Ok s -> s | Error _ -> "" in
        let content =
          match head with
          | Some h -> ( match git_out ~root [ "show"; h ^ ":" ^ p ] with Ok s -> s | Error _ -> "")
          | None -> ( try read_file (Filename.concat root p) with _ -> "")
        in
        let added = split_lines diff |> List.filter (fun l -> starts_with ~prefix:"+" l && not (starts_with ~prefix:"+++" l)) |> List.map (fun l -> String.sub l 1 (String.length l - 1)) in
        { Rules.path = p; diff; content; added })
      names
  in
  let head_rev_sha = match head with Some h -> h | None -> (match git_out ~root [ "rev-parse"; "HEAD" ] with Ok s -> trim s | Error _ -> "") in
  { Rules.root; base = base_rev; head = head_rev; head_rev = head_rev_sha; files; scope = "root" }

(* ---------- scope inference ---------- *)

let scope_for_paths (tree : tree) (paths : string list) : string =
  let best = ref "root" in
  let best_score = ref 0 in
  let seg_of name = String.lowercase_ascii (List.hd (List.rev (String.split_on_char ':' name))) in
  List.iter
    (fun name ->
      let seg = seg_of name in
      let segs = String.split_on_char '/' seg |> List.filter (fun s -> s <> "") in
      if segs <> [] then
        let score =
          List.fold_left
            (fun n p ->
              let segs_p = String.lowercase_ascii p |> String.split_on_char '/' in
              let hit = List.exists (fun x -> List.exists (fun s -> x = s || x = s ^ "s" || starts_with ~prefix:(s ^ "-") x || contains x s) segs) segs_p in
              if hit then n + 1 else n)
            0 paths
        in
        if score > !best_score || (score = !best_score && score > 0 && List.length (String.split_on_char ':' name) > List.length (String.split_on_char ':' !best)) then (
          best := name;
          best_score := score))
    (scope_names tree);
  !best

(* ---------- conformance ---------- *)

let active_exception (m : meta) : string option =
  let today = now_date () in
  List.find_map
    (fun ex ->
      let re = Str.regexp "expires: *\\([0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\\)" in
      let expired =
        try
          ignore (Str.search_forward re ex.raw 0);
          Str.matched_group 1 ex.raw < today
        with Not_found -> false
      in
      if expired then None else Some ex.id)
    m.exceptions

let finding_to_json (f : finding) : Yojson.Safe.t =
  let fields =
    [ ("item", `String f.item) ]
    @ (match f.scope with Some s -> [ ("scope", `String s) ] | None -> [])
    @ (match f.rule with Some r -> [ ("rule", `String r) ] | None -> [])
    @ [ ("outcome", `String f.outcome) ]
    @ (match f.kind with Some k -> [ ("kind", `String k) ] | None -> [])
    @ (match f.message with Some m -> [ ("message", `String m) ] | None -> [])
    @ (match f.question with Some q -> [ ("question", `String q) ] | None -> [])
    @ (match f.reason with Some r -> [ ("reason", `String r) ] | None -> [])
    @ (if f.errors = [] then [] else [ ("errors", `List (List.map (fun e -> `String e) f.errors)) ])
    @ (match f.predicate with Some p -> [ ("predicate", `String p) ] | None -> [])
    @ (match f.evidence with Some e -> [ ("evidence", `String e) ] | None -> [])
    @ (match f.exception_ with Some e -> [ ("exception", `String e) ] | None -> [])
  in
  `Assoc fields

let verdict_to_json (v : verdict) : Yojson.Safe.t =
  if v.result = "error" then
    `Assoc
      [
        ("result", `String v.result);
        ("error", (match v.error with Some e -> `String e | None -> `String ""));
        ("findings", `List []);
        ("obligations", `List []);
      ]
  else
  let fields =
    [
      ("scope", `String v.scope);
      ("scope_chain", `List (List.map (fun s -> `String s) v.scope_chain));
      ("revision", `Assoc [ ("base", `String v.base); ("head", `String v.head); ("head_sha", `String v.head_sha) ]);
      ("change_class", match v.change_class with Some c -> `String c | None -> `Null);
      ("surfaces", `List (List.map (fun s -> `String s) v.surfaces));
      ("changed_files", `List (List.map (fun s -> `String s) v.changed_files));
      ("result", `String v.result);
      ("findings", `List (List.map finding_to_json v.findings));
      ("obligations", `List (List.map (fun s -> `String s) v.obligations));
      ("overridden", `List (List.map (fun o -> `Assoc ([ ("item", `String o.item); ("outcome", `String "overridden") ] @ (match o.by with Some b -> [ ("by", `String b) ] | None -> []))) v.overridden));
    ]
    @ (match v.error with Some e -> [ ("error", `String e) ] | None -> [])
  in
  `Assoc fields

let error_verdict (msg : string) : verdict =
  { scope = ""; scope_chain = []; base = ""; head = ""; head_sha = ""; change_class = None; surfaces = []; changed_files = [];
    result = "error"; error = Some msg; findings = []; obligations = []; overridden = [] }

let find_meta_by_name (metas : meta list) (name : string) : meta option = List.find_opt (fun m -> m.name = name) metas

let conform (rulings_dir : string) (o : options) : verdict =
  let root = Filename.dirname rulings_dir in
  let tree = load_scopes root in
  let scope_errors = validate_scopes tree root in
  if scope_errors <> [] then error_verdict (String.concat "; " scope_errors)
  else
    let project_root = match o.project_root with Some p -> p | None -> root in
    let change = build_change project_root o.base o.head in
    let paths =
      List.map (fun f -> f.Rules.path) change.files
      |> List.filter (fun p -> not (starts_with ~prefix:"rulings/" p || starts_with ~prefix:"evidence/" p || starts_with ~prefix:"proposals/" p))
    in
    let resolved_scope = match o.scope with Some s -> s | None -> scope_for_paths tree paths in
    if entry_of tree resolved_scope = None then error_verdict (Printf.sprintf "unknown scope \"%s\"" resolved_scope)
    else (
      change.scope <- resolved_scope;
      let cfg = Rules.load_config root in
      let glossary = Rules.glossary_of_config cfg in
      let owners = Rules.read_owners root in
      let reviews = Rules.reviews_of_config cfg in
      let metas = all_metas rulings_dir in
      let eff = resolve_effective metas tree resolved_scope in
      let ctx =
        { Rules.glossary; owners; reviews; run_checks = o.run_checks;
          timeout_s = (match o.timeout_ms with Some ms -> float_of_int ms /. 1000. | None -> 60.);
          tree; change; descendants = false }
      in
      let findings = ref [] in
      let obligations = ref [] in
      let surfaces = Rules.surfaces_of change (Rules.surface_patterns_of_config cfg) in
      List.iter
        (fun m ->
          match m.rules with
          | None ->
              if m.type_ = "law" || m.type_ = "amendment" then
                findings :=
                  { item = m.name; scope = Some m.scope; rule = None; outcome = "needs_decision"; kind = Some "ruleless-law";
                    question = Some (Printf.sprintf "Law %s has no rules; a human must judge whether this change conforms." m.name);
                    message = None; reason = None; errors = []; predicate = None; evidence = None; exception_ = None }
                  :: !findings
          | Some text -> (
              let parsed = Rules.parse_rules_text ~version:(if m.rules_version = 0 then Rules.rules_version else m.rules_version) text in
              if parsed.errors <> [] then
                findings :=
                  { item = m.name; scope = None; rule = None; outcome = "needs_decision"; kind = Some "rule-error"; errors = parsed.errors;
                    message = None; question = None; reason = None; predicate = None; evidence = None; exception_ = None }
                  :: !findings
              else
                List.iter
                  (fun rule ->
                    let applies = Rules.rule_applies ctx rule in
                    match applies with
                    | Rules.Fail -> () (* not applicable *)
                    | Rules.Unknown ->
                        findings :=
                          { item = m.name; scope = None; rule = Some rule.name; outcome = "needs_decision"; kind = None;
                            reason = Some (Printf.sprintf "when condition could not be decided: %s" (String.trim (Option.value rule.when_ ~default:"")));
                            message = None; question = None; errors = []; predicate = None; evidence = None; exception_ = None }
                          :: !findings
                    | Rules.Pass -> (
                        let v, ev_text = Rules.eval_rule ctx rule in
                        let outcome = match v with Rules.Pass -> "conforms" | Rules.Fail -> "violates" | Rules.Unknown -> "needs_decision" in
                        let predicate = match rule.predicate with Some (src, _) -> Some src | None -> None in
                        let ex = if outcome = "violates" then active_exception m else None in
                        let outcome, exception_ = match ex with Some id -> ("excepted", Some id) | None -> (outcome, None) in
                        findings :=
                          { item = m.name; scope = None; rule = Some rule.name; outcome; kind = None; message = rule.message; question = None; reason = None;
                            errors = []; predicate; evidence = ev_text; exception_ }
                          :: !findings;
                        if outcome = "violates" then
                          obligations := Printf.sprintf "fix the change, or record a ruling that changes %s (rule %s)" m.name rule.name :: !obligations))
                  parsed.rules))
        eff.effective;
      List.iter
        (fun c ->
          findings :=
            { item = String.concat " / " c.ids; scope = None; rule = None; outcome = "needs_decision"; kind = Some "conflict"; question = Some c.reason;
              message = None; reason = None; errors = []; predicate = None; evidence = None; exception_ = None }
            :: !findings)
        eff.conflicts;
      let overridden =
        List.filter_map
          (fun id ->
            let by =
              List.find_map
                (fun m -> if List.mem id m.overrides || List.mem id m.narrows then Some m.name else None)
                eff.effective
            in
            Some { item = id; by })
          eff.overridden
      in
      let findings = List.rev !findings in
      let any_violation = List.exists (fun f -> f.outcome = "violates") findings in
      let any_decision = List.exists (fun f -> f.outcome = "needs_decision") findings in
      let result = if any_violation then "blocked" else if any_decision then "needs_human_decision" else if !obligations <> [] then "conforms_with_obligations" else "conforms" in
      {
        scope = resolved_scope;
        scope_chain = eff.chain;
        base = change.Rules.base;
        head = change.Rules.head;
        head_sha = change.Rules.head_rev;
        change_class = o.change_class;
        surfaces;
        changed_files = List.map (fun f -> f.Rules.path) change.files;
        result;
        error = None;
        findings;
        obligations = List.rev !obligations;
        overridden;
      })

let format_verdict (v : verdict) : string =
  let short s = if String.length s > 7 then String.sub s 0 7 else s in
  let b = Buffer.create 256 in
  Buffer.add_string b (Printf.sprintf "Conformance: %s (scope %s; %s..%s)\n" v.result v.scope (short v.base) (short v.head_sha));
  (match v.error with Some e -> Buffer.add_string b (Printf.sprintf "error: %s\n" e) | None -> ());
  List.iter
    (fun (f : finding) ->
      Buffer.add_string b (Printf.sprintf "- %s%s: %s" f.item (match f.rule with Some r -> " / " ^ r | None -> "") f.outcome);
      (match f.message with Some m -> Buffer.add_string b (" — " ^ m) | None -> ());
      (match f.evidence with Some e -> Buffer.add_string b (" [" ^ e ^ "]") | None -> ());
      (match f.question with Some q -> Buffer.add_string b (" — " ^ q) | None -> ());
      Buffer.add_char b '\n')
    v.findings;
  List.iter (fun o -> Buffer.add_string b (Printf.sprintf "  obligation: %s\n" o)) v.obligations;
  Buffer.contents b
