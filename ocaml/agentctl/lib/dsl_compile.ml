(** Agent System DSL v1 compiler, ported from dsh-agent-system-dsl
    src/compile.js. Produces the same deterministic bundle files
    (package.json, cordis.patch.yml, manifest.generated.json, README.md and
    generated skills). *)

open Dsl_validate

let preset_plugin = "@deepseek-ai/dsh-agent-preset"
let persona_plugin = "@deepseek-ai/dsh-persona"
let native_registry_plugin = "@deepseek-ai/dsh-tool-registry-native"
let subagent_tool_plugin = "@deepseek-ai/dsh-tool-subagent"
let fs_plugin = "@deepseek-ai/dsh-tool-fs"
let search_plugin = "@deepseek-ai/dsh-tool-fs-search"
let web_plugin = "@deepseek-ai/dsh-tool-web"
let skill_fs_plugin = "@deepseek-ai/dsh-skill-filesystem"
let skill_tool_plugin = "@deepseek-ai/dsh-tool-skill"
let bash_plugin = "@deepseek-ai/dsh-tool-bash"
let schedule_plugin = "@deepseek-ai/dsh-tool-schedule"

let str s = `String s
let jlist xs = `List xs
let jobj fields = `Assoc fields

let member k j = match j with `Assoc f -> List.assoc_opt k f | _ -> None
let get_str k j = match member k j with Some (`String s) -> s | _ -> ""
let get_list k j = match member k j with Some (`List l) -> l | _ -> []
let get_bool k j = match member k j with Some (`Bool b) -> b | _ -> false
let get_int k j = match member k j with Some (`Int i) -> i | _ -> 0

(* ---- JSON pretty printing matching JSON.stringify(obj, null, 2) ------ *)

let json_escape s =
  let b = Buffer.create (String.length s + 2) in
  Buffer.add_char b '"';
  String.iter
    (fun c ->
      match c with
      | '"' -> Buffer.add_string b "\\\""
      | '\\' -> Buffer.add_string b "\\\\"
      | '\n' -> Buffer.add_string b "\\n"
      | '\r' -> Buffer.add_string b "\\r"
      | '\t' -> Buffer.add_string b "\\t"
      | c when Char.code c < 0x20 -> Buffer.add_string b (Printf.sprintf "\\u%04x" (Char.code c))
      | c -> Buffer.add_char b c)
    s;
  Buffer.add_char b '"';
  Buffer.contents b

let json_number = function
  | `Int i -> string_of_int i
  | `Float f ->
      if Float.is_integer f then Printf.sprintf "%.1f" f else Printf.sprintf "%.17g" f
  | _ -> "0"

let rec json_pretty ?(indent = 0) j =
  let pad n = String.make n ' ' in
  match j with
  | `Null -> "null"
  | `Bool b -> string_of_bool b
  | `Int _ | `Float _ -> json_number j
  | `Intlit s -> s
  | `String s -> json_escape s
  | `List [] -> "[]"
  | `List xs ->
      let inner = List.map (fun x -> pad (indent + 2) ^ json_pretty ~indent:(indent + 2) x) xs in
      "[\n" ^ String.concat ",\n" inner ^ "\n" ^ pad indent ^ "]"
  | `Assoc [] -> "{}"
  | `Assoc fields ->
      let inner =
        List.map (fun (k, v) -> pad (indent + 2) ^ json_escape k ^ ": " ^ json_pretty ~indent:(indent + 2) v) fields
      in
      "{\n" ^ String.concat ",\n" inner ^ "\n" ^ pad indent ^ "}"

(* ---- YAML emitter matching the JS yaml stringify options used by
        compile.js: lineWidth 0, blockQuote literal, defaultStringType PLAIN,
        defaultKeyType PLAIN. ------------------------------------------- *)

let yaml_plain_safe s =
  s <> ""
  && not (List.mem s [ "null"; "~"; "true"; "false"; "yes"; "no"; "on"; "off" ])
  && not (String.contains s '#')
  && not (String.contains s '\n')
  && (let okc = ref true in String.iteri (fun i c -> if c = ':' && (i = String.length s - 1 || s.[i+1] = ' ') then okc := false) s; !okc)
  && s.[0] <> '@' && s.[0] <> '`'
  && (let ok = ref true in
      String.iter (fun c -> if not ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c = '-' || c = '_' || c = '.' || c = '/' || c = ' ' || c = '(' || c = ')' || c = ',' || c = ':' || c = '"' || c = '\'' || c = '@') then ok := false) s;
      !ok)
  && s.[0] <> ' ' && s.[String.length s - 1] <> ' '
  && (match int_of_string_opt s with Some _ -> false | None -> true)
  && (match float_of_string_opt s with Some _ -> false | None -> true)

let yaml_scalar s =
  if yaml_plain_safe s then s else json_escape s

let yaml_key k =
  if yaml_plain_safe k then k else json_escape k

(* Emit a value at the given indent. Lists of mappings use the "- key: v"
   style the JS yaml library produces. *)
let rec yaml_emit ~indent j =
  let pad = String.make indent ' ' in
  match j with
  | `Null -> pad ^ "null\n"
  | `Bool b -> pad ^ string_of_bool b ^ "\n"
  | `Int i -> pad ^ string_of_int i ^ "\n"
  | `Intlit i -> pad ^ i ^ "\n"
  | `Float _ -> pad ^ json_number j ^ "\n"
  | `String s ->
      if String.contains s '\n' then
        let lines = String.split_on_char '\n' s in
        let body = String.concat "" (List.map (fun l -> pad ^ "  " ^ l ^ "\n") lines) in
        pad ^ "|\n" ^ body
      else pad ^ yaml_scalar s ^ "\n"
  | `List [] -> pad ^ "[]\n"
  | `List xs ->
      let b = Buffer.create 64 in
      List.iter
        (fun x ->
          match x with
          | `Assoc fields when fields <> [] ->
              (* first field on the "- " line, rest indented by 2 *)
              let first = ref true in
              List.iter
                (fun (k, v) ->
                  let emit_kv prefix k v =
                    match v with
                    | `Assoc (_ :: _) | `List (_ :: _) ->
                        Buffer.add_string b (prefix ^ yaml_key k ^ ":\n" ^ yaml_emit ~indent:(indent + 4) v)
                    | `String sv when String.contains sv '\n' ->
                        let lines = String.split_on_char '\n' sv in
                        let lines = if List.length lines > 0 && List.nth lines (List.length lines - 1) = "" then (let rec drop_last = function [] -> [] | [ _ ] -> [] | x :: xs -> x :: drop_last xs in drop_last lines) else lines in
                        let body = String.concat "" (List.map (fun l -> if l = "" then "\n" else String.make (indent + 4) ' ' ^ l ^ "\n") lines) in
                        Buffer.add_string b (prefix ^ yaml_key k ^ ": |\n" ^ body)
                    | _ -> Buffer.add_string b (prefix ^ yaml_key k ^ ": " ^ yaml_inline v ^ "\n")
                  in
                  if !first then (first := false; emit_kv (pad ^ "- ") k v)
                  else emit_kv (pad ^ "  ") k v)
                fields
          | _ -> Buffer.add_string b (pad ^ "- " ^ yaml_inline x ^ "\n"))
        xs;
      Buffer.contents b
  | `Assoc [] -> pad ^ "{}\n"
  | `Assoc fields ->
      let b = Buffer.create 64 in
      List.iter
        (fun (k, v) ->
          match v with
          | `Assoc (_ :: _) | `List (_ :: _) -> Buffer.add_string b (pad ^ yaml_key k ^ ":\n" ^ yaml_emit ~indent:(indent + 2) v)
          | `String sv when String.contains sv '\n' ->
              let lines = String.split_on_char '\n' sv in
              let lines = if List.length lines > 0 && List.nth lines (List.length lines - 1) = "" then (let rec drop_last = function [] -> [] | [ _ ] -> [] | x :: xs -> x :: drop_last xs in drop_last lines) else lines in
              let body = String.concat "" (List.map (fun l -> if l = "" then "\n" else String.make (indent + 2) ' ' ^ l ^ "\n") lines) in
              Buffer.add_string b (pad ^ yaml_key k ^ ": |\n" ^ body)
          | _ -> Buffer.add_string b (pad ^ yaml_key k ^ ": " ^ yaml_inline v ^ "\n"))
        fields;
      Buffer.contents b

and yaml_inline = function
  | `String s when String.contains s '\n' -> "|"
  | `String s -> yaml_scalar s
  | `Int i -> string_of_int i
  | `Intlit i -> i
  | `Float _ as f -> json_number f
  | `Bool b -> string_of_bool b
  | `Null -> "null"
  | `List [] -> "[]"
  | `Assoc [] -> "{}"
  | _ -> ""


(* ---- tool mounts ------------------------------------------------------ *)

let tool_mounts =
  [
    ("read", (fs_plugin, [ ("read", true); ("readImage", false); ("write", false); ("edit", false); ("applyPatch", false) ]));
    ("write", (fs_plugin, [ ("read", false); ("readImage", false); ("write", true); ("edit", false); ("applyPatch", false) ]));
    ("edit", (fs_plugin, [ ("read", false); ("readImage", false); ("write", false); ("edit", true); ("applyPatch", false) ]));
    ("apply_patch", (fs_plugin, [ ("read", false); ("readImage", false); ("write", false); ("edit", false); ("applyPatch", true) ]));
    ("read_image", (fs_plugin, [ ("read", false); ("readImage", true); ("write", false); ("edit", false); ("applyPatch", false) ]));
    ("glob", (search_plugin, [ ("sampleOverCapGlobResults", false) ]));
    ("grep", (search_plugin, [ ("sampleOverCapGlobResults", false) ]));
    ("web_search", (web_plugin, [ ("search", true); ("fetch", false) ]));
    ("web_fetch", (web_plugin, [ ("search", false); ("fetch", true) ]));
  ]

let allow_of_role role = match member "allow" role with Some (`List xs) -> List.filter_map (function `String s -> Some s | _ -> None) xs | _ -> []

let build_tool_mounts role =
  let allow = allow_of_role role in
  let selected = ref [] in
  List.iter
    (fun (name, (plugin, cfg)) ->
      if List.mem name allow then
        match List.assoc_opt plugin !selected with
        | None -> selected := !selected @ [ (plugin, cfg) ]
        | Some existing ->
            let merged =
              List.map
                (fun (flag, enabled) ->
                  let prior = match List.assoc_opt flag existing with Some b -> b | None -> false in
                  (flag, prior || enabled))
                cfg
            in
            selected := List.map (fun (p, c) -> if p = plugin then (p, merged) else (p, c)) !selected)
    tool_mounts;
  let plugins = ref [] in
  List.iter
    (fun (plugin, cfg) ->
      let id = if plugin = fs_plugin then "fs" else if plugin = search_plugin then "search" else "web" in
      plugins := !plugins @ [ jobj [ ("id", str id); ("name", str plugin); ("config", jobj (List.map (fun (k, v) -> (k, `Bool v)) cfg)) ] ])
    !selected;
  if List.mem "bash" allow then plugins := !plugins @ [ jobj [ ("id", str "tool-bash"); ("name", str bash_plugin); ("config", jobj []) ] ];
  if List.exists (fun n -> List.mem n allow) [ "schedule_create"; "schedule_edit"; "schedule_list"; "schedule_view" ] then
    plugins := !plugins @ [ jobj [ ("id", str "tool-schedule"); ("name", str schedule_plugin); ("config", jobj []) ] ];
  !plugins

let bundle_skills_expr model role =
  let preset = get_str "preset" role in
  let name = get_str "name" model in
  Printf.sprintf
    "process.getBuiltinModule('node:path').join(process.getBuiltinModule('node:path').dirname(process.getBuiltinModule('node:module').createRequire(process.getBuiltinModule('node:url').fileURLToPath(ctx.baseUrl)).resolve(%s)), %s)"
    (json_escape ("@local/" ^ name ^ "-bundle/package.json"))
    (json_escape ("skills/" ^ preset))

let build_persona_prefix role minimal =
  let skills = get_list "skills" role in
  let skills_line =
    if skills <> [] then "Skills (guidance only): " ^ String.concat ", " (List.map (function `String s -> s | _ -> "") skills)
    else "Skills (guidance only): none"
  in
  let strict = not minimal in
  let host_skills =
    if strict && skills <> [] && List.mem "skill" (allow_of_role role) then
      "\nSkills listed above that have no bundle file are host skills: load them with the skill tool.\n"
    else ""
  in
  get_str "purpose" role ^ "\n\n" ^ skills_line ^ "\n" ^ host_skills

let build_patch model =
  let roles = match member "roles" model with Some (`Assoc f) -> f | _ -> [] in
  let minimal = get_str "mode" model = "minimal" in
  let role_ids = List.sort (fun (a, _) (b, _) -> String.compare a b) roles in
  let insert = ref [] in
  List.iteri
    (fun index (_role_id, role) ->
      let plugins = ref [] in
      if minimal then
        plugins := [ jobj [ ("id", str "persona"); ("name", str persona_plugin); ("config", jobj [ ("prefix", str (build_persona_prefix role minimal)) ]) ] ]
      else
        plugins :=
          [
            jobj [ ("id", str "persona"); ("name", str persona_plugin); ("config", jobj [ ("prefix", str (build_persona_prefix role minimal)) ]) ];
          ]
          @ build_tool_mounts role
          @ [ jobj [ ("id", str "tool-registry-native"); ("name", str native_registry_plugin); ("config", jobj [ ("allow", jlist (List.map str (List.sort String.compare (allow_of_role role)))) ]) ] ];
      if minimal then
        plugins :=
          !plugins
          @ build_tool_mounts role
          @ [
              jobj
                [
                  ("id", str "tool-registry-native");
                  ("name", str native_registry_plugin);
                  ("config", if member "allow" role = Some `Null then jobj [] else jobj [ ("allow", jlist (List.map str (List.sort String.compare (allow_of_role role)))) ]);
                ];
            ]
          @ (let skills = get_list "skills" role in
             let allow = member "allow" role in
             if skills <> [] && (allow = Some `Null || List.mem "skill" (allow_of_role role)) then
               [
                 jobj
                   [
                     ("id", str "skill-filesystem");
                     ("name", str skill_fs_plugin);
                     ("config", jobj [ ("providerName", str ("agent-system-" ^ get_str "preset" role)); ("includeDefaultRoots", `Bool false); ("watch", `Bool false); ("customSkillDirs", jlist [ jobj [ ("__jsExpr", str (bundle_skills_expr model role)) ] ]) ]);
                   ];
                 jobj [ ("id", str "tool-skill"); ("name", str skill_tool_plugin); ("config", jobj []) ];
               ]
             else [])
      else if get_list "skills" role <> [] && List.mem "skill" (allow_of_role role) then
        plugins :=
          !plugins
          @ [
              jobj
                [
                  ("id", str "skill-filesystem");
                  ("name", str skill_fs_plugin);
                  ("config", jobj [ ("providerName", str ("agent-system-" ^ get_str "preset" role)); ("includeDefaultRoots", `Bool true); ("watch", `Bool false); ("customSkillDirs", jlist [ jobj [ ("__jsExpr", str (bundle_skills_expr model role)) ] ]) ]);
                ];
              jobj [ ("id", str "tool-skill"); ("name", str skill_tool_plugin); ("config", jobj []) ];
            ];
      let delegates = get_list "delegatesTo" role in
      if delegates <> [] && ((not minimal) || member "allow" role = Some `Null || List.mem "subagent" (allow_of_role role)) then (
        let role_tbl = match member "roles" model with Some (`Assoc f) -> f | _ -> [] in
        let delegate_presets =
          List.filter_map (fun d -> match d with `String s -> (match List.assoc_opt s role_tbl with Some r -> Some (get_str "preset" r) | None -> None) | _ -> None) delegates
        in
        let allowed = List.sort_uniq String.compare delegate_presets in
        let agent_preset = match delegates with `String first :: _ -> (match List.assoc_opt first role_tbl with Some r -> get_str "preset" r | None -> "") | _ -> "" in
        (* Upstream compile.js emits maxDepth only in minimal mode. The strict-mode
           delegation depth is enforced by validation and the runtime preset; we
           keep byte parity with the Node compiler. *)
        let max_depth_field =
          if minimal then
            match member "maxDepth" role with
            | Some (`Int i) -> [ ("maxDepth", `Int i) ]
            | _ -> []
          else []
        in
        let subagent_cfg =
          [ ("provider", str "spawn"); ("toolName", str "subagent"); ("agentPreset", str agent_preset); ("allowedAgentPresets", jlist (List.map str allowed)) ]
          @ max_depth_field
        in
        plugins :=
          !plugins
          @ [
              jobj
                [
                  ("id", str "delegation");
                  ("name", str "cordis:group");
                  ("group", `Bool true);
                  ("config", jlist [ jobj [ ("id", str "tool-subagent"); ("name", str subagent_tool_plugin); ("config", jobj subagent_cfg) ] ]);
                ];
            ]);
      insert :=
        !insert
        @ [
            jobj
              [
                ("id", str ("preset-" ^ get_str "preset" role));
                ("name", str preset_plugin);
                ("config", jobj [ ("id", str (get_str "preset" role)); ("name", str (get_str "name" role)); ("description", str (get_str "description" role)); ("order", `Int (10 * (index + 1))); ("plugins", jlist !plugins) ]);
              ];
          ])
    role_ids;
  [ jobj [ ("insert", jlist !insert) ] ]

let build_package_json model =
  let name = get_str "name" model in
  let version = get_str "version" model in
  jobj [ ("name", str ("@local/" ^ name ^ "-bundle")); ("version", str version); ("type", str "module"); ("dsh", jobj [ ("bundle", jobj [ ("patch", str "./cordis.patch.yml") ]) ]) ]

let build_patch_yaml patch model =
  let header =
    String.concat "\n"
      [
        Printf.sprintf "# Generated by agent-system-dsl from manifest \"%s\" v%s." (get_str "name" model) (get_str "version" model);
        "# Do not edit by hand; regenerate with `agent-dsl build`.";
        "# NOTE: Agent presets are NOT security sandboxes. Tool allowlists are a hard";
        "# name intersection only, and persona \"Skills\" lines are guidance for the model,";
        "# not a hard filter. Do not rely on this bundle for privilege isolation.";
        "";
      ]
  in
  header ^ yaml_emit ~indent:0 (`List patch)

let skill_files model sources =
  let roles = match member "roles" model with Some (`Assoc f) -> f | _ -> [] in
  let files = ref [] in
  let name = get_str "name" model in
  List.iter
    (fun (_, role) ->
      let skills = get_list "skills" role in
      if skills <> [] then
        List.iter
          (fun s ->
            let sname = match s with `String x -> x | _ -> "" in
            let preset = get_str "preset" role in
            let content =
              match List.assoc_opt sname sources with
              | Some c -> c
              | None ->
                  Printf.sprintf "---\nname: %s\ndescription: %s\n---\n\n# %s\n\nGenerated guidance for %s.\n\n%s\n" sname
                    (json_escape (name ^ " guidance"))
                    sname name (get_str "purpose" role)
            in
            files := (preset ^ "/" ^ sname, content) :: !files)
          skills)
    roles;
  !files

let build_skill_files_minimal model =
  let roles = match member "roles" model with Some (`Assoc f) -> f | _ -> [] in
  let files = ref [] in
  let name = get_str "name" model in
  List.iter
    (fun (_, role) ->
      let skills = get_list "skills" role in
      let allow = member "allow" role in
      if skills <> [] && (allow = Some `Null || List.mem "skill" (allow_of_role role)) then
        List.iter
          (fun s ->
            let sname = match s with `String x -> x | _ -> "" in
            let preset = get_str "preset" role in
            let content =
              Printf.sprintf "---\nname: %s\ndescription: %s\n---\n\n# %s\n\nGenerated guidance for %s.\n\n%s\n" sname
                (json_escape (name ^ " guidance"))
                sname name (get_str "purpose" role)
            in
            files := (preset ^ "/" ^ sname, content) :: !files)
          skills)
    roles;
  !files

let build_readme model =
  let roles = match member "roles" model with Some (`Assoc f) -> f | _ -> [] in
  let profiles = match member "profiles" model with Some (`Assoc f) -> f | _ -> [] in
  let role_ids = List.sort (fun (a, _) (b, _) -> String.compare a b) roles in
  let profile_ids = List.sort (fun (a, _) (b, _) -> String.compare a b) profiles in
  let role_rows =
    String.concat "\n"
      (List.map
         (fun (id, r) ->
           let delegates = match get_list "delegatesTo" r with [] -> "—" | ds -> String.concat ", " (List.map (function `String s -> s | _ -> "") ds) in
           let profile = match member "profile" r with Some (`String p) -> p | _ -> "undefined" in
           Printf.sprintf "| `%s` | `%s` | `%s` | %s | %d |" id (get_str "preset" r) profile delegates (get_int "maxDepth" r))
         role_ids)
  in
  let profile_rows =
    String.concat "\n"
      (List.map
         (fun (id, p) ->
           let extend = match get_list "extend" p with [] -> "—" | es -> String.concat ", " (List.map (function `String s -> s | _ -> "") es) in
           let allow =
             match member "allow" p with
             | Some (`List xs) -> String.concat ", " (List.map (function `String s -> s | _ -> "") xs)
             | _ -> "Inherited from Host"
           in
           Printf.sprintf "| `%s` | %s | %s |" id extend allow)
         profile_ids)
  in
  let minimal = get_str "mode" model = "minimal" in
  let skill_doc =
    if minimal then
      "- `skills` are guidance only: persona text (\"Skills (guidance only): ...\") is not a hard filter. When `skill` is allowed (or `allow` is omitted), generated skill files are mounted by the preset filesystem provider and the skill tool is available. With an explicit allowlist excluding `skill`, files are omitted. Host skill roots remain controlled by the Host composition."
    else
      "- `skills` are guidance only in the persona text; they are not a hard filter. Skill files under `skills/<preset>/<name>/SKILL.md` (hand-written `skills/<name>/SKILL.md` next to the manifest, or generated placeholders) are emitted for every listed skill. A role whose allowlist includes `skill` gets the bundle filesystem provider and the `skill` tool."
  in
  Printf.sprintf
    "# %s — Agent System bundle\n\nGenerated by **Agent System DSL v1** (`%s`). Do not edit generated files\nby hand; edit the source manifest and rebuild.\n\n- **Name:** %s\n- **Version:** %s\n- **Category:** %s\n- **Tags:** %s\n\n## Files\n\n| File | Purpose |\n|---|---|\n| `package.json` | Bundle metadata; declares `dsh.bundle.patch` |\n| `cordis.patch.yml` | Cordis patch inserting one agent preset per role |\n| `manifest.generated.json` | Normalized model (resolved profiles and roles) |\n| `README.md` | This file |%s\n\n## Roles\n\n| Role | Preset | Profile | Delegates to | maxDepth |\n|---|---|---|---|---|\n%s\n\n## Profiles\n\n| Profile | Extends | Resolved allowlist |\n|---|---|---|\n%s\n\n## CLI usage\n\n```sh\nagent-dsl validate <manifest> [--json]        # check a manifest (exit 0/1, 2 on IO)\nagent-dsl build <manifest> [-o dir] [--json]  # compile to a bundle (default: dist/)\nagent-dsl inspect <manifest> [--json]         # print the normalized model\nagent-dsl --help | --version\n```\n\n## Install notes\n\nThe generated bundle is **not installed into any live DSH profile** by this tool.\nIt is a plain package directory with a `dsh.bundle.patch` declaration. To try it\nwithout touching your live profile, copy the output directory somewhere and\ninstall it into a scratch profile with DSH's own plugin command (for example\n`dsh plugin --profile <scratch> add <path-to-bundle>`), then inspect that\nprofile. Do not point it at your default/live profile unless you intend to\nchange it.\n\n## Limits (v1)\n\n- Presets are **not security sandboxes**. `tool-registry-native`'s `allow` is a\n  hard name intersection: listed tools are offered only while a provider\n  registers them, and unlisted names are rejected. It does not restrict what a\n  permitted tool can do.\n%s%s\n- The delegation group is emitted only when a role has `delegatesTo`. The\n  default `agentPreset` is the first delegate's preset (manifest order);\n  `allowedAgentPresets` is the sorted unique set of delegate presets.\n- Only the fields in the v1 schema are supported. `model`, `sandbox`,\n  `approval`, `tools` and `budget` role fields are rejected as unknown.\n- Compilation is pure and deterministic: no timestamps, absolute paths,\n  randomness or source file paths appear in the output.\n"
    (get_str "name" model) (get_str "dsl" model) (get_str "name" model) (get_str "version" model) (get_str "category" model)
    (match get_list "tags" model with [] -> "—" | ts -> String.concat ", " (List.map (function `String s -> s | _ -> "") ts))
    (if minimal then "\n| `skills/<preset>/<name>/SKILL.md` | Generated guidance, when selected and the skill tool is allowed or inherited |" else "")
    role_rows profile_rows
    (if minimal then "- **Minimal opt-in:** `mode: minimal` allows omitted profiles and role `allow`. A role inherits its profile (or the Host, with no allowlist); omitted `allow` is not an empty allowlist. An explicit allow emits the corresponding built-in tool mounts and a native name intersection. It does not restrict what permitted tools can do, and capabilities not declared here retain the Host composition. Preset filesystem skills are an additive catalog, not an isolation boundary.\n" else "")
    skill_doc

let compile (raw : Yojson.Safe.t) ?(skill_sources = []) () : (Yojson.Safe.t, Yojson.Safe.t list) result =
  match normalize raw with
  | Error errs -> Error errs
  | Ok model ->
      let patch = build_patch model in
      let files =
        [
          ("package.json", json_pretty (build_package_json model) ^ "\n");
          ("cordis.patch.yml", build_patch_yaml patch model);
          ("manifest.generated.json", json_pretty model ^ "\n");
          ("README.md", build_readme model);
        ]
      in
      let skill_entries =
        if get_str "mode" model = "minimal" then build_skill_files_minimal model else skill_files model skill_sources
      in
      let skill_entries =
        List.sort (fun (a, _) (b, _) -> String.compare a b) (List.map (fun (n, c) -> ("skills/" ^ n ^ "/SKILL.md", c)) skill_entries)
      in
      Ok (`Assoc (List.map (fun (k, v) -> (k, `String v)) (files @ skill_entries)))
