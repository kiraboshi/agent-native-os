(* rulings CLI: scope add|list|effective, record, conform, evidence record,
   check, mcp. Scoped-constitution port of the rulings prototype. *)

open Cmdliner
open Rulings

let err fmt =
  Printf.ksprintf
    (fun s ->
      prerr_endline ("rulings: " ^ s);
      exit 2)
    fmt

let json_out j = print_endline (Yojson.Safe.to_string j)

let repo_t =
  Arg.(value & opt string "." & info [ "repo" ] ~docv:"DIR" ~doc:"Repository root (default: cwd).")

(* ---------- scope ---------- *)

let scope_add name parent owner approvers repo =
  let parent = match parent with "null" | "" -> None | p -> Some p in
  try
    let t = Scope.add_scope repo ~name ~parent ~owner ~approvers in
    ignore t;
    let parent_s = match parent with Some p -> p | None -> "none" in
    print_endline (Printf.sprintf "scope %s added (owner %s, parent %s); %d scopes in the tree" name owner parent_s (List.length t.Scope.scopes))
  with Failure m -> err "%s" m

let scope_list repo =
  let t = Scope.load_scopes repo in
  if t.Scope.scopes = [] then print_endline "No scopes yet. Run \"rulings scope add root --parent null --owner <you>\"."
  else
    List.iter
      (fun (name, e) ->
        let depth = max 0 (List.length (Scope.scope_chain t name) - 1) in
        let parent = match e.Scope.parent with Some p -> p | None -> "none" in
        print_endline (Printf.sprintf "%s%s (owner %s, parent %s)" (String.make (2 * depth) ' ') name e.Scope.owner parent))
      t.Scope.scopes

let scope_effective scope json repo =
  let t = Scope.load_scopes repo in
  let scope = match scope with Some s -> s | None -> "root" in
  try
    let errs = Scope.validate_scopes t repo in
    if errs <> [] then failwith (String.concat "\n" errs);
    let eff = Scope.resolve_effective (Scope.all_metas (Filename.concat repo "rulings")) t scope in
    let j =
      `Assoc
        [
          ("scope", `String scope);
          ("chain", `List (List.map (fun s -> `String s) eff.Scope.chain));
          ("effective",
            `List
              (List.map
                 (fun (m : Scope.meta) ->
                   `Assoc
                     [ ("id", `String m.name); ("type", `String m.type_); ("policy", `String m.policy); ("scope", `String m.scope); ("status", `String m.status) ])
                 eff.Scope.effective));
          ("overridden", `List (List.map (fun s -> `String s) eff.Scope.overridden));
          ("conflicts", `List (List.map (fun (c : Scope.conflict) -> `Assoc [ ("ids", `List (List.map (fun s -> `String s) c.ids)); ("reason", `String c.reason) ]) eff.Scope.conflicts));
        ]
    in
    if json then json_out j
    else (
      print_endline (Printf.sprintf "Effective constitution for %s (%s):" scope (String.concat " > " eff.Scope.chain));
      List.iter (fun (m : Scope.meta) -> print_endline (Printf.sprintf "- %s [%s, %s, %s]" m.name m.type_ m.policy m.scope)) eff.Scope.effective;
      if eff.Scope.overridden <> [] then print_endline ("overridden: " ^ String.concat ", " eff.Scope.overridden);
      List.iter (fun (c : Scope.conflict) -> print_endline (Printf.sprintf "CONFLICT: %s — %s" (String.concat " / " c.ids) c.reason)) eff.Scope.conflicts)
  with Failure m -> err "%s" m

(* ---------- record ---------- *)

let read_record_file path =
  match Json.of_string (Util.read_file path) with
  | Ok j -> Record.rec_of_yojson j
  | Error m -> err "cannot read record JSON %s: %s" path m

let record_cmd repo scope type_ policy overrides narrows file json =
  let r = read_record_file file in
  let r = { r with scope; type_; policy } in
  let r = { r with overrides; narrows = narrows } in
  let missing = Record.validate r in
  if missing <> [] then err "record is incomplete: %s" (String.concat "; " missing);
  let id = Record.ruling_id r in
  let rulings_dir = Filename.concat repo "rulings" in
  Util.mkdir_p rulings_dir;
  let scoped = scope <> None || type_ <> None || policy <> None || overrides <> [] || narrows <> [] in
  let tree = Scope.load_scopes repo in
  let metas = Scope.all_metas rulings_dir in
  let m0 : Scope.meta =
    { name = id; path = Filename.concat rulings_dir (id ^ ".md"); status = "in force";
      scope = (match r.scope with Some s -> s | None -> "root");
      type_ = (match r.type_ with Some t -> t | None -> "ruling");
      policy = (match r.policy with Some p -> p | None -> if (match r.type_ with Some "law" -> true | _ -> false) then "immutable" else "narrowable");
      decided = Some r.date; decider = r.decider; authority = r.authority; rules_version = r.rules_version;
      overrides = r.overrides; narrows = r.narrows; depends_on = r.depends_on; constrained_by = [];
      supersedes = r.supersedes_list; exceptions = List.map (fun x -> { Scope.raw = x; id = x; policy = None }) r.exceptions; rules = r.rules; body = ""; src = "" }
  in
  if scoped then (
    if tree.Scope.scopes = [] then err "this ledger has no scopes.yaml scope tree; run \"rulings scope add root --parent null --owner <you>\" first";
    (match Scope.entry_of tree m0.scope with None -> err "unknown scope \"%s\" (see \"rulings scope list\")" m0.scope | Some _ -> ());
    let errs = Scope.override_errors metas tree m0 @ Scope.policy_errors metas m0 @ Scope.law_errors metas tree m0 in
    if errs <> [] then err "%s" (String.concat "\n" errs);
    let owner = match Scope.owner_of tree m0.scope with Some o -> o | None -> "" in
    if m0.type_ = "law" || m0.type_ = "amendment" || m0.policy = "immutable" then (
      let decider = match m0.decider with Some d -> d | None -> "" in
      if decider <> owner then err "%s is not the owner of %s (%s)" decider m0.scope owner));
  let path = Filename.concat rulings_dir (id ^ ".md") in
  if Util.file_exists path then err "already recorded as %s (same words, question, session and message)" id;
  Util.write_file path (Record.render_record id r ());
  (* mark override targets *)
  List.iter
    (fun target ->
      match List.find_opt (fun (m : Scope.meta) -> m.name = target) metas with
      | Some t when Util.file_exists t.path ->
          let src = Util.read_file t.path in
          let replaced = Str.global_replace (Str.regexp "^status: \\(in force\\|overridden by [a-z0-9-]+\\)$") ("status: overridden by " ^ id) src in
          Util.write_file t.path replaced
      | _ -> ())
    r.overrides;
  let abs = if Filename.is_relative path then Filename.concat (Sys.getcwd ()) path else path in
  let out = `Assoc [ ("id", `String id); ("path", `String abs) ] in
  if json then json_out out else print_endline (id ^ " -> " ^ path)

(* ---------- conform ---------- *)

let conform_cmd repo scope base head change_class json no_run_checks timeout_ms =
  (match timeout_ms with Some ms when ms <= 0 -> err "timeout_ms must be a positive integer" | _ -> ());
  let o =
    {
      Conform.scope;
      base;
      head;
      change_class;
      run_checks = not no_run_checks;
      timeout_ms;
      project_root = None;
    }
  in
  let v = Conform.conform (Filename.concat repo "rulings") o in
  if json then print_endline (Yojson.Safe.pretty_to_string (Conform.verdict_to_json v)) else print_string (Conform.format_verdict v);
  exit (Conform.exit_code v)

(* ---------- check ---------- *)

let check_cmd repo =
  let errs = ref [] in
  let tree = Scope.load_scopes repo in
  errs := Scope.validate_scopes tree repo @ !errs;
  let metas = Scope.all_metas (Filename.concat repo "rulings") in
  List.iter
    (fun (m : Scope.meta) ->
      if tree.Scope.scopes <> [] then (
        if Scope.entry_of tree m.scope = None then errs := Printf.sprintf "rulings/%s.md: unknown scope \"%s\"" m.name m.scope :: !errs
        else
          errs :=
            Scope.override_errors metas tree m @ Scope.policy_errors metas m @ Scope.law_errors metas tree m
            @ Scope.ruling_errors metas tree m @ !errs))
    metas;
  errs := Record.check_body_immutability repo @ !errs;
  if !errs = [] then (print_endline "check: ok"; exit 0)
  else (
    List.iter (fun e -> prerr_endline ("check: " ^ e)) (List.rev !errs);
    exit 1)

(* ---------- evidence ---------- *)

let evidence_record repo subject revision verdict scope =
  let day = Util.now_date () in
  let sha =
    match Util.git_out ~root:repo [ "rev-parse"; "--short"; revision ] with
    | Ok s -> Util.trim s
    | Error _ -> "working"
  in
  let dir = Filename.concat (Filename.concat repo "evidence") "conformance" in
  Util.mkdir_p dir;
  let path = Filename.concat dir (Printf.sprintf "%s-%s.json" day sha) in
  let j =
    `Assoc
      [
        ("kind", `String "conformance-evidence");
        ("date", `String day);
        ("scope", `String scope);
        ("subject", `String subject);
        ("revision", `String revision);
        ("result", `String verdict);
        ("note", `String "Dated evidence, never binding.");
      ]
  in
  Util.write_file path (Yojson.Safe.pretty_to_string j);
  print_endline (Printf.sprintf "evidence recorded at evidence/conformance/%s-%s.json" day sha)

(* ---------- mcp ---------- *)

let mcp_handle ~(default_repo : string) (j : Yojson.Safe.t) (respond : (string * Yojson.Safe.t) list -> unit) : unit =
  let id = Json.member_opt "id" j in
  let method_ = Json.string_opt "method" j in
  ignore id;
  match method_ with
  | Some "initialize" ->
      let params = match Json.member_opt "params" j with Some p -> p | None -> `Assoc [] in
      let requested = Json.string_opt "protocolVersion" params in
      let protocol = match requested with Some "2025-03-26" -> "2025-03-26" | Some "2024-11-05" -> "2024-11-05" | _ -> "2025-03-26" in
      respond
        [ ("result", `Assoc [ ("protocolVersion", `String protocol); ("serverInfo", `Assoc [ ("name", `String "rulings-mcp"); ("version", `String "0.1.0") ]); ("capabilities", `Assoc [ ("tools", `Assoc [ ("listChanged", `Bool false) ]) ]) ]) ]
  | Some "ping" -> respond [ ("result", `Assoc []) ]
  | Some "tools/list" ->
      let tool =
        `Assoc
          [
            ("name", `String "rulings_conform");
            ("description", `String "Given a change (a git range in the ledger or project repository, or the working tree), check whether it conforms to the governance of its scope: the laws and rulings in force for the scope resolved from the changed paths, evaluated with the three-valued rule language. Returns conforms, conforms_with_obligations, needs_human_decision, blocked or error. A rule that cannot be decided, a law with no rules, and a failed check are unknown and never pass; a blocked result means do not proceed without a human decision.");
            ("inputSchema",
              `Assoc
                [
                  ("type", `String "object");
                  ("properties",
                    `Assoc
                      [
                        ("scope", `Assoc [ ("type", `String "string"); ("description", `String "Scope path to evaluate against (default: inferred from the changed paths, root when none match).") ]);
                        ("base", `Assoc [ ("type", `String "string"); ("description", `String "Base revision of the change (default: merge base with origin/main, else HEAD~1).") ]);
                        ("head", `Assoc [ ("type", `String "string"); ("description", `String "Head revision of the change (default: the working tree).") ]);
                        ("change_class", `Assoc [ ("type", `String "string"); ("description", `String "Optional change class label recorded in the verdict.") ]);
                        ("run_checks", `Assoc [ ("type", `String "boolean"); ("description", `String "Run evidence check(\"…\") commands (default: true). When false they count as unknown, never pass."); ("default", `Bool true) ]);
                        ("timeout_ms", `Assoc [ ("type", `String "integer"); ("minimum", `Int 1); ("description", `String "Timeout per check command in milliseconds (default: 60000).") ]);
                        ("repo", `Assoc [ ("type", `String "string"); ("description", `String "Optional path to the project repository the change is in, when the change is not in the ledger itself. The ledger at repoRoot supplies the governance.") ]);
                      ]);
                  ("additionalProperties", `Bool false);
                ]);
          ]
      in
      respond [ ("result", `Assoc [ ("tools", `List [ tool ]) ]) ]
  | Some "tools/call" ->
      let params = match Json.member_opt "params" j with Some p -> p | None -> `Assoc [] in
      let name = match Json.string_opt "name" params with Some n -> n | None -> "" in
      let args = match Json.member_opt "arguments" params with Some a -> a | None -> `Assoc [] in
      if name = "" then
        respond [ ("error", `Assoc [ ("code", `Int (-32602)); ("message", `String "Invalid params: missing tool name") ]) ]
      else if name <> "rulings_conform" then
        respond [ ("error", `Assoc [ ("code", `Int (-32602)); ("message", `String ("Unknown tool: " ^ name)) ]) ]
      else
        let project_repo = match Json.string_opt "repo" args with Some r -> r | None -> default_repo in
        let timeout_ms = Json.int_opt "timeout_ms" args in
        (match timeout_ms with
        | Some ms when ms <= 0 ->
            respond [ ("error", `Assoc [ ("code", `Int (-32602)); ("message", `String "timeout_ms must be a positive integer") ]) ]
        | _ ->
            let o =
              {
                Conform.scope = Json.string_opt "scope" args;
                base = Json.string_opt "base" args;
                head = Json.string_opt "head" args;
                change_class = Json.string_opt "change_class" args;
                run_checks = (match Json.bool_opt "run_checks" args with Some b -> b | None -> true);
                timeout_ms;
                project_root = Some project_repo;
              }
            in
            let v = Conform.conform (Filename.concat default_repo "rulings") o in
            let jout = Conform.verdict_to_json v in
            let fields = match jout with `Assoc f -> f | _ -> [] in
            let fields = fields @ [ ("formatted", `String (Conform.format_verdict v)) ] in
            respond
              [ ("result", `Assoc [ ("content", `List [ `Assoc [ ("type", `String "text"); ("text", `String (Yojson.Safe.to_string (`Assoc fields))) ] ]) ]) ])
  | _ -> respond [ ("error", `Assoc [ ("code", `Int (-32601)); ("message", `String "Method not found") ]) ]

let mcp_loop default_repo =
  let rec loop () =
    match input_line stdin with
    | line ->
        (match Json.of_string (String.trim line) with
        | Error _ ->
            print_endline (Yojson.Safe.to_string (`Assoc [ ("jsonrpc", `String "2.0"); ("id", `Null); ("error", `Assoc [ ("code", `Int (-32700)); ("message", `String "Parse error") ]) ]));
            flush stdout
        | Ok j ->
            let id = Json.member_opt "id" j in
            let jsonrpc_ok = match Json.string_opt "jsonrpc" j with Some "2.0" -> true | _ -> false in
            if not jsonrpc_ok then (
              print_endline (Yojson.Safe.to_string (`Assoc [ ("jsonrpc", `String "2.0"); ("id", match id with Some i -> i | None -> `Null); ("error", `Assoc [ ("code", `Int (-32600)); ("message", `String "Invalid Request") ]) ]));
              flush stdout)
            else if Json.member_opt "id" j <> None then (
              let respond fields =
                let base = [ ("jsonrpc", `String "2.0") ] @ (match id with Some i -> [ ("id", i) ] | None -> []) in
                print_endline (Yojson.Safe.to_string (`Assoc (base @ fields)));
                flush stdout
              in
              mcp_handle ~default_repo j respond));
        loop ()
    | exception End_of_file -> ()
  in
  loop ()

(* ---------- cmdliner ---------- *)

let scope_add_cmd =
  let name = Arg.(required & pos 0 (some string) None & info [] ~docv:"NAME") in
  let parent = Arg.(value & opt string "null" & info [ "parent" ] ~docv:"SCOPE|null" ~doc:"Parent scope, or null for the root.") in
  let owner = Arg.(value & opt string "" & info [ "owner" ] ~docv:"PERSON") in
  let approver = Arg.(value & opt_all string [] & info [ "approver" ] ~docv:"PERSON") in
  let repo = repo_t in
  Cmd.v (Cmd.info "add" ~doc:"Add a scope to scopes.yaml.") Term.(const scope_add $ name $ parent $ owner $ approver $ repo)

let scope_list_cmd =
  Cmd.v (Cmd.info "list" ~doc:"List scopes.") Term.(const scope_list $ repo_t)

let scope_effective_cmd =
  let scope = Arg.(value & opt (some string) None & info [ "scope" ] ~docv:"SCOPE") in
  let json = Arg.(value & flag & info [ "json" ]) in
  Cmd.v (Cmd.info "effective" ~doc:"Show the effective constitution for a scope.") Term.(const scope_effective $ scope $ json $ repo_t)

let scope_cmd =
  Cmd.group (Cmd.info "scope" ~doc:"Manage the scope tree.") [ scope_add_cmd; scope_list_cmd; scope_effective_cmd ]

let record_cmd_term =
  let scope = Arg.(value & opt (some string) None & info [ "scope" ] ~docv:"SCOPE") in
  let type_ = Arg.(value & opt (some string) None & info [ "type" ] ~docv:"law|ruling|amendment") in
  let policy = Arg.(value & opt (some string) None & info [ "policy" ] ~docv:"immutable|narrowable|overridable") in
  let overrides = Arg.(value & opt_all string [] & info [ "overrides" ] ~docv:"ID") in
  let narrows = Arg.(value & opt_all string [] & info [ "narrows" ] ~docv:"ID") in
  let file = Arg.(required & pos 0 (some file) None & info [] ~docv:"FILE") in
  let json = Arg.(value & flag & info [ "json" ]) in
  let repo = repo_t in
  Cmd.v (Cmd.info "record" ~doc:"Record a ruling from a JSON record file.") Term.(const record_cmd $ repo $ scope $ type_ $ policy $ overrides $ narrows $ file $ json)

let conform_cmd_term =
  let scope = Arg.(value & opt (some string) None & info [ "scope" ] ~docv:"SCOPE") in
  let base = Arg.(value & opt (some string) None & info [ "base" ] ~docv:"REV") in
  let head = Arg.(value & opt (some string) None & info [ "head" ] ~docv:"REV") in
  let change_class = Arg.(value & opt (some string) None & info [ "change-class" ] ~docv:"CLASS") in
  let json = Arg.(value & flag & info [ "json" ]) in
  let no_run_checks = Arg.(value & flag & info [ "no-run-checks" ] ~doc:"Do not run evidence check commands (they become unknown).") in
  let timeout_ms = Arg.(value & opt (some int) None & info [ "timeout-ms" ] ~docv:"MS") in
  let repo = repo_t in
  Cmd.v (Cmd.info "conform" ~doc:"Check whether a change conforms to the governance of its scope.") Term.(const conform_cmd $ repo $ scope $ base $ head $ change_class $ json $ no_run_checks $ timeout_ms)

let check_cmd_term = Cmd.v (Cmd.info "check" ~doc:"Validate scopes, policy guards and immutable headers.") Term.(const check_cmd $ repo_t)

let evidence_record_term =
  let subject = Arg.(value & opt string "conformance" & info [ "subject" ] ~docv:"SUBJECT") in
  let revision = Arg.(value & opt string "HEAD" & info [ "revision" ] ~docv:"REV") in
  let verdict = Arg.(value & opt string "unknown" & info [ "verdict" ] ~docv:"VERDICT") in
  let scope = Arg.(value & opt string "root" & info [ "scope" ] ~docv:"SCOPE") in
  let repo = repo_t in
  Cmd.v (Cmd.info "record" ~doc:"Write a dated, non-binding conformance evidence record.") Term.(const evidence_record $ repo $ subject $ revision $ verdict $ scope)

let evidence_cmd = Cmd.group (Cmd.info "evidence" ~doc:"Conformance evidence.") [ evidence_record_term ]

let mcp_cmd = Cmd.v (Cmd.info "mcp" ~doc:"Run the stdio MCP server (rulings_conform).") Term.(const mcp_loop $ repo_t)

let main =
  Cmd.group
    (Cmd.info "rulings" ~version:"0.1.0" ~doc:"Scoped constitution: scopes, rulings, rules and conformance.")
    ~default:Term.(const (fun () -> exit 0) $ const ())
    [ scope_cmd; record_cmd_term; conform_cmd_term; check_cmd_term; evidence_cmd; mcp_cmd ]

let () = exit (Cmd.eval main)
