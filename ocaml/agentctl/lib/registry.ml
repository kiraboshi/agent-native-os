(** Agent registry reconciler (design: docs/notes/agent-registry.md).

    Declared intended state lives in a JSON registry (registry/agents.json).
    [check] compares it read-only with the host's DSH / comms surfaces;
    [plan] lists the changes [apply] would make; [apply] creates the missing
    identity surfaces (msgboard principals via the local API, XMPP accounts
    via prosodyctl, wake tasks) and installs declared bundles into the DSH
    profile. Channels are independent: an undeclared channel is not checked.

    No credentials are ever printed: tokens and passwords are read from or
    written to files with 0600 permissions and never included in the report. *)

let make_error code path message = `Assoc [ ("code", `String code); ("path", `String path); ("message", `String message) ]

(* ---- JSON helpers ---------------------------------------------------- *)

let assoc = function `Assoc f -> f | _ -> []
let member k j = List.assoc_opt k (assoc j)
let str_opt k j = match member k j with Some (`String s) -> Some s | _ -> None
let str_default k j d = Option.value ~default:d (str_opt k j)
let list_of k j = match member k j with Some (`List l) -> l | _ -> []
let str_list_of k j = List.filter_map (function `String s -> Some s | _ -> None) (list_of k j)
let bool_of k j d = match member k j with Some (`Bool b) -> b | _ -> d

(* ---- registry loading ------------------------------------------------- *)

type channel = Msgboard of string | Xmpp of string * string option
(* msgboard principal; xmpp (account, wake task title option) *)

type agent = {
  id : string;
  team : string;
  status : string; (* installed | placeholder *)
  preset : string;
  bundle : string;
  owns : string list;
  msgboard : string option;
  xmpp : (string * string option) option;
}

type registry = { version : int; agents : agent list }

let parse_agent j =
  let channels = Option.value ~default:(`Assoc []) (member "channels" j) in
  let msgboard =
    match member "msgboard" channels with Some m -> str_opt "principal" m | None -> None
  in
  let xmpp =
    match member "xmpp" channels with
    | Some m -> (
        match str_opt "account" m with
        | Some acct ->
            let wake =
              match member "wake" m with
              | Some w -> str_opt "task" w
              | None -> None
            in
            Some (acct, wake)
        | None -> None)
    | None -> None
  in
  {
    id = str_default "id" j "";
    team = str_default "team" j "";
    status = str_default "status" j "installed";
    preset = str_default "preset" j "";
    bundle = str_default "bundle" j "";
    owns = str_list_of "owns" j;
    msgboard;
    xmpp;
  }

let load path =
  match
    try Ok (In_channel.with_open_bin path In_channel.input_all) with Sys_error msg -> Error (make_error "E_IO" path msg)
  with
  | Error e -> Error [ e ]
  | Ok text -> (
      match Yojson.Safe.from_string text with
      | exception Yojson.Json_error msg -> Error [ make_error "E_REGISTRY_PARSE" path ("invalid registry JSON: " ^ msg) ]
      | `Assoc _ as j ->
          let agents = List.map parse_agent (list_of "agents" j) in
          Ok { version = (match member "version" j with Some (`Int i) -> i | _ -> 1); agents }
      | _ -> Error [ make_error "E_REGISTRY_PARSE" path "registry must be a JSON object" ])

(* ---- host surfaces (read-only) --------------------------------------- *)

let home_dir () = try Sys.getenv "HOME" with Not_found -> "/home/kirakira"

let dsh_home () =
  match Sys.getenv_opt "DSH_HOME" with Some h when h <> "" -> h | _ -> Filename.concat (home_dir ()) ".dsh"

(** A cell root (<root>/cells/<id>) carries its own DSH profile, comms
    (prosody accounts, msgboard db) and sessions. A cell-scoped check reads
    those instead of the host surfaces. *)
type scope = { cell : string option; root : string }

let scope_suffix scope = match scope.cell with None -> "host" | Some cid -> "cell:" ^ cid

let cell_dir scope =
  match scope.cell with
  | None -> None
  | Some cid -> Some (Filename.concat (Filename.concat scope.root "cells") cid)

(** DSH home used by the check: a cell carries its own dsh-home. *)
let dsh_home_for scope =
  match cell_dir scope with
  | None -> dsh_home ()
  | Some d -> Filename.concat d "dsh-home"

let profile_dir_for scope profile =
  let base = Filename.concat (dsh_home_for scope) "profiles" in
  let dir = Filename.concat base profile in
  match scope.cell with
  | Some _ -> if Sys.file_exists (Filename.concat dir "package.json") then dir else Filename.concat base "cell"
  | None -> dir

let profile_name_for scope profile =
  match scope.cell with
  | None -> profile
  | Some _ -> if Sys.file_exists (Filename.concat (profile_dir_for scope profile) "package.json") then profile else "cell"

(** Read the profile's package.json: bundles list, package.json exists. *)
let profile_bundles ?(scope = { cell = None; root = "" }) profile =
  let dir = profile_dir_for scope profile in
  let pkg = Filename.concat dir "package.json" in
  let pkg_dir = dir in
  match In_channel.with_open_bin pkg In_channel.input_all with
  | exception Sys_error _ -> (`Missing, [])
  | text -> (
      match Yojson.Safe.from_string text with
      | exception _ -> (`Bad, [])
      | j ->
          let bundles =
            match member "dsh" j with
            | Some d -> (
                match member "profile" d with Some p -> str_list_of "bundles" p | None -> [])
            | None -> []
          in
          (`Ok pkg_dir, bundles))

(** Parse preset ids from a bundle's cordis.patch.yml (or the maintenance bundle):
    lines `id: preset-<preset>` under config `id: <preset>`. *)
let presets_in_bundle dir =
  let patch = Filename.concat dir "cordis.patch.yml" in
  match In_channel.with_open_bin patch In_channel.input_all with
  | exception Sys_error _ -> []
  | text ->
      let out = ref [] in
      List.iter
        (fun line ->
          let t = String.trim line in
          let prefix = "- id: preset-" in
          let prefix2 = "id: preset-" in
          let strip p = String.sub t (String.length p) (String.length t - String.length p) in
          if String.length t > String.length prefix && String.sub t 0 (String.length prefix) = prefix then out := strip prefix :: !out
          else if String.length t > String.length prefix2 && String.sub t 0 (String.length prefix2) = prefix2 then out := strip prefix2 :: !out)
        (String.split_on_char '\n' text);
      List.rev !out

let resolve_bundle_dir ?(scope = { cell = None; root = "" }) profile bundle =
  let dir = profile_dir_for scope profile in
  let pkg = Filename.concat dir "package.json" in
  let deps = match In_channel.with_open_bin pkg In_channel.input_all with exception Sys_error _ -> [] | text -> (match Yojson.Safe.from_string text with exception _ -> [] | j -> (match member "dependencies" j with Some (`Assoc d) -> d | _ -> [])) in
  match List.assoc_opt bundle deps with
  | Some (`String v) when String.length v > 5 && String.sub v 0 5 = "link:" -> Some (String.sub v 5 (String.length v - 5))
  | _ -> None

let read_cell_json scope =
  match cell_dir scope with
  | None -> None
  | Some d -> (
      match In_channel.with_open_bin (Filename.concat d "cell.json") In_channel.input_all with
      | exception Sys_error _ -> None
      | text -> (match Yojson.Safe.from_string text with exception _ -> None | j -> Some j))

(** XMPP accounts inside a cell: prosodyctl list accounts or the accounts file. *)
let cell_xmpp_accounts scope =
  match cell_dir scope with
  | None -> None
  | Some d ->
      let f = Filename.concat (Filename.concat d "agent-xmpp") "accounts.json" in
      (match In_channel.with_open_bin f In_channel.input_all with
       | exception Sys_error _ -> None
       | text -> (match Yojson.Safe.from_string text with `Assoc l -> Some (List.map fst l) | _ -> None))

(** Sessions inside a cell: cells/<id>/runtime/sessions/* or cells/<id>/dsh-home. *)
let cell_session_exists scope =
  match cell_dir scope with
  | None -> None
  | Some d ->
      let roots = [ Filename.concat d "runtime/sessions"; Filename.concat d "dsh-home/sessions"; Filename.concat d "sessions" ] in
      let found = List.exists (fun r -> try Sys.file_exists r && Sys.is_directory r && Array.length (Sys.readdir r) > 0 with _ -> false) roots in
      Some found

let cell_msgboard_principals scope =
  match cell_dir scope with
  | None -> None
  | Some d ->
      let db = Filename.concat d "comms/msgboard/board-data/board.db" in
      if not (Sys.file_exists db) then None
      else
        let cmd = Printf.sprintf "python3 -c %s %s" (Filename.quote "import sqlite3,sys,json;c=sqlite3.connect('file:'+sys.argv[1]+'?mode=ro',uri=True);print(json.dumps([{'id':r[0],'disabled':bool(r[1])} for r in c.execute('SELECT external_id, disabled FROM principals')]))") (Filename.quote db) in
        let ic = Unix.open_process_in cmd in
        let b = Buffer.create 512 in
        (try while true do Buffer.add_channel b ic 1 done with End_of_file -> ());
        ignore (Unix.close_process_in ic);
        match Yojson.Safe.from_string (Buffer.contents b) with
        | exception _ -> None
        | `List xs -> Some (List.filter_map (function `Assoc f -> (match List.assoc_opt "id" f with Some (`String id) -> Some (id, bool_of "disabled" (`Assoc f) false) | _ -> None) | _ -> None) xs)
        | _ -> None

(** DSH dump-config: run once, cache text + exit status. *)
let dump_cache = ref None

let dump_config dsh_bin profile =
  match !dump_cache with
  | Some x -> x
  | None ->
      let cmd = Printf.sprintf "%s --profile %s --dump-config 2>/dev/null" (Filename.quote dsh_bin) (Filename.quote profile) in
      let text, status =
        try
          let ic = Unix.open_process_in cmd in
          let b = Buffer.create 8192 in
          (try while true do Buffer.add_channel b ic 1 done with End_of_file -> ());
          let st = Unix.close_process_in ic in
          (Buffer.contents b, st)
        with _ -> ("", Unix.WEXITED 127)
      in
      let r = (text, status) in
      dump_cache := Some r;
      r

let dsh_bin () = match Sys.getenv_opt "DSH_BIN" with Some b when b <> "" -> b | _ -> "dsh"

(** XMPP accounts: ~/.config/agent-xmpp/accounts.json keys (localpart@domain). *)
let xmpp_accounts () =
  let f = Filename.concat (Filename.concat (home_dir ()) ".config/agent-xmpp") "accounts.json" in
  match In_channel.with_open_bin f In_channel.input_all with
  | exception Sys_error _ -> None
  | text -> (
      match Yojson.Safe.from_string text with
      | exception _ -> None
      | j -> Some (List.map fst (assoc j)))

(** msgboard principals: read the local board's sqlite (read-only) when present,
    otherwise the HTTP API. Returns None when neither is available. *)
let msgboard_principals () =
  let db =
    match Sys.getenv_opt "MSGBOARD_DB" with
    | Some p -> Some p
    | None ->
        let c1 = Filename.concat (home_dir ()) "Documents/deepseek-harness/default-workspace/fleet/fireworks-deepseek/msgboard/board-data/board.db" in
        if Sys.file_exists c1 then Some c1 else None
  in
  match db with
  | Some path -> (
      let cmd = Printf.sprintf "python3 -c %s %s" (Filename.quote (Printf.sprintf "import sqlite3,sys,json;c=sqlite3.connect('file:'+sys.argv[1]+'?mode=ro',uri=True);print(json.dumps([{'id':r[0],'disabled':bool(r[1])} for r in c.execute('SELECT external_id, disabled FROM principals')]))")) (Filename.quote path) in
      let ic = Unix.open_process_in cmd in
      let b = Buffer.create 1024 in
      (try while true do Buffer.add_channel b ic 1 done with End_of_file -> ());
      ignore (Unix.close_process_in ic);
      match Yojson.Safe.from_string (Buffer.contents b) with
      | exception _ -> None
      | `List xs -> Some (List.filter_map (function `Assoc f -> (match List.assoc_opt "id" f with Some (`String id) -> Some (id, bool_of "disabled" (`Assoc f) false) | _ -> None) | _ -> None) xs)
      | _ -> None)
  | None -> None

(** Schedule tasks: ~/.dsh/storages/schedule.json tables.tasks[*].record.title. *)
let schedule_tasks ?(scope = { cell = None; root = "" }) () =
  let f = Filename.concat (dsh_home_for scope) "storages/schedule.json" in
  match In_channel.with_open_bin f In_channel.input_all with
  | exception Sys_error _ -> None
  | text -> (
      match Yojson.Safe.from_string text with
      | exception _ -> None
      | j -> (
          match member "tables" j with
          | Some t -> (
              match member "tasks" t with
              | Some (`Assoc tasks) ->
                  Some
                    (List.filter_map
                       (fun (_, v) ->
                         let r = match member "record" v with Some x -> x | None -> v in
                         match str_opt "title" r with Some title -> Some title | None -> None)
                       tasks)
              | _ -> Some [])
          | None -> Some []))

(** Session dirs: ~/.dsh/sessions/<encoded-cwd>/<session-id>. *)
let session_exists_for name =
  let root = Filename.concat (dsh_home ()) "sessions" in
  try
    let dirs = Sys.readdir root in
    let found = ref false in
    let searched = ref false in
    Array.iter
      (fun d ->
        let p = Filename.concat root d in
        if (try Sys.is_directory p with _ -> false) then
          let entries = try Sys.readdir p with _ -> [||] in
          Array.iter
            (fun e ->
              if String.length e > 8 && String.sub e 0 8 = "session-" then (
                searched := true;
                let sp = Filename.concat p e in
                let matches =
                  try
                    let meta = Filename.concat sp "meta.json" in
                    if Sys.file_exists meta then
                      match Yojson.Safe.from_string (In_channel.with_open_bin meta In_channel.input_all) with
                      | `Assoc f -> (
                          match List.assoc_opt "title" f with Some (`String t) -> String.length t > 0 && (try ignore (Str.search_forward (Str.regexp_string name) t 0); true with Not_found -> false) | _ -> false)
                      | _ -> false
                    else false
                  with _ -> false
                in
                if matches then found := true))
            entries)
      dirs;
    if !found then true else if not !searched then false else false
  with Sys_error _ -> false

(* ---- checks ---------------------------------------------------------- *)

type result = { agent : agent; checks : (string * string * string * string) list }

(* layer, check, result (PASS|FAIL|UNKNOWN|WARN|NOT_DECLARED), evidence *)

let check_agent ~profile ~scope ~dump ~bundles ~xmpp ~msgboard ~tasks agent =
  let checks = ref [] in
  let add layer check res evidence = checks := (layer, check, res, evidence) :: !checks in
  (* preset installed: look in the bundle's patch and in the composed dump *)
  let bundle_dir = resolve_bundle_dir ~scope profile agent.bundle in
  let bundle_presets = match bundle_dir with Some d -> presets_in_bundle d | None -> [] in
  let in_dump = String.length dump > 0 && (try ignore (Str.search_forward (Str.regexp_string agent.preset) dump 0); true with Not_found -> false) in
  let preset_ev =
    if List.mem agent.preset bundle_presets then Printf.sprintf "bundle %s cordis.patch.yml contains preset %s" agent.bundle agent.preset
    else if in_dump then Printf.sprintf "dsh --profile %s --dump-config contains preset %s" profile agent.preset
    else Printf.sprintf "preset %s not found in bundle patch or --dump-config" agent.preset
  in
  add "preset" "preset.installed" (if List.mem agent.preset bundle_presets || in_dump then "PASS" else "FAIL") (preset_ev ^ " [" ^ scope_suffix scope ^ "]");
  add "bundle" "bundle.listed"
    (if List.mem agent.bundle bundles then "PASS" else "FAIL")
    (Printf.sprintf "dsh.profile.bundles %s %s [%s]" (if List.mem agent.bundle bundles then "contains" else "lacks") agent.bundle (scope_suffix scope));
  add "profile" "profile.clean"
    (if String.length dump > 0 then "PASS" else "UNKNOWN")
    (Printf.sprintf "dsh --profile %s --dump-config: %s [%s]" profile (if String.length dump > 0 then "config composed" else "no output") (scope_suffix scope));
  let session_res =
    match scope.cell with
    | Some _ -> (match cell_session_exists scope with Some true -> "PASS" | Some false -> "FAIL" | None -> "UNKNOWN")
    | None -> if session_exists_for agent.id then "PASS" else "UNKNOWN"
  in
  add "session" "session.exists" session_res (Printf.sprintf "sessions %s [%s]" (if session_res = "PASS" then "present" else if session_res = "FAIL" then "absent" else "unavailable") (scope_suffix scope));
  (match agent.msgboard with
   | None -> add "msgboard" "msgboard.principal" "NOT_DECLARED" "no msgboard channel declared"
   | Some principal -> (
       match msgboard with
       | None -> add "msgboard" "msgboard.principal" "UNKNOWN" "msgboard principals unavailable (no board db or API token)"
       | Some ps -> (
           match List.assoc_opt principal ps with
           | None -> add "msgboard" "msgboard.principal" "FAIL" (Printf.sprintf "msgboard principals: %s absent [%s]" principal (scope_suffix scope))
           | Some true -> add "msgboard" "msgboard.principal" "FAIL" (Printf.sprintf "msgboard principal %s is disabled [%s]" principal (scope_suffix scope))
           | Some false -> add "msgboard" "msgboard.principal" "PASS" (Printf.sprintf "msgboard principal %s exists and is enabled [%s]" principal (scope_suffix scope)))));
  (match agent.xmpp with
   | None -> add "xmpp" "xmpp.account" "NOT_DECLARED" "no xmpp channel declared"
   | Some (acct, wake) -> (
       (match xmpp with
        | None -> add "xmpp" "xmpp.account" "UNKNOWN" "xmpp accounts file unavailable"
        | Some accounts ->
            add "xmpp" "xmpp.account" (if List.mem acct accounts then "PASS" else "FAIL")
              (Printf.sprintf "agent-xmpp accounts.json %s %s [%s]" (if List.mem acct accounts then "contains" else "lacks") acct (scope_suffix scope)));
       (match wake with
        | None -> add "wake" "wake.active" "NOT_DECLARED" "no wake declared for xmpp"
        | Some title -> (
            match tasks with
            | None -> add "wake" "wake.active" "UNKNOWN" "schedule storage unavailable"
            | Some ts -> add "wake" "wake.active" (if List.mem title ts then "PASS" else "FAIL") (Printf.sprintf "schedule tasks %s task \"%s\" [%s]" (if List.mem title ts then "contain" else "lack") title (scope_suffix scope))))));
  { agent; checks = List.rev !checks }

let run_check ?(cell = None) ?(root = "") ~registry_path ~profile ~dsh_bin_opt () =
  match load registry_path with
  | Error errs -> Error errs
  | Ok reg ->
      let scope = { cell; root } in
      let dsh = match dsh_bin_opt with Some b -> b | None -> dsh_bin () in
      dump_cache := None;
      let dump, _status = dump_config dsh profile in
      let _, bundles = profile_bundles ~scope profile in
      let xmpp = match cell_xmpp_accounts scope with Some x -> Some x | None -> xmpp_accounts () in
      let msgboard = match cell_msgboard_principals scope with Some x -> Some x | None -> msgboard_principals () in
      let tasks = schedule_tasks ~scope () in
      let results = List.map (check_agent ~profile ~scope ~dump ~bundles ~xmpp ~msgboard ~tasks) (List.sort (fun a b -> String.compare a.id b.id) reg.agents) in
      let count r = List.length (List.filter (fun (_, _, res, _) -> res = r) (List.concat_map (fun x -> x.checks) results)) in
      let summary =
        `Assoc
          [
            ("pass", `Int (count "PASS"));
            ("fail", `Int (count "FAIL"));
            ("unknown", `Int (count "UNKNOWN"));
            ("warn", `Int (count "WARN"));
            ("not_declared", `Int (count "NOT_DECLARED"));
          ]
      in
      let agents_json =
        List.map
          (fun r ->
            let placeholder = r.agent.status = "placeholder" in
            `Assoc
              [
                ("id", `String r.agent.id);
                ("team", `String r.agent.team);
                ("status", `String r.agent.status);
                ("expected_missing", `Bool placeholder);
                ( "checks",
                  `List
                    (List.map
                       (fun (layer, check, res, evidence) ->
                         `Assoc [ ("layer", `String layer); ("check", `String check); ("result", `String res); ("evidence", `String evidence) ])
                       r.checks) );
              ])
          results
      in
      let report =
        `Assoc
          [
            ("registry", `String registry_path);
            ("registry_version", `Int reg.version);
            ("generated_at", `Null);
            ("profile", `String profile);
            ("scope", `String (scope_suffix scope));
            ("summary", summary);
            ("agents", `List agents_json);
          ]
      in
      let fails = count "FAIL" in
      Ok (report, fails)

(* ---- plan / apply ---------------------------------------------------- *)

type action = { kind : string; target : string; detail : string }

(** Resolve a declared bundle to a directory: an explicit path (if it is a
    directory) or the profile's linked dependency for that bundle name. *)
let bundle_source_dir profile bundle =
  if Sys.file_exists bundle && (try Sys.is_directory bundle with _ -> false) then Some bundle
  else resolve_bundle_dir profile bundle

let plan_actions ~registry_path ~profile ~dsh_bin_opt:_ =
  match load registry_path with
  | Error errs -> Error errs
  | Ok reg ->
      let _, bundles = profile_bundles profile in
      let xmpp = xmpp_accounts () in
      let msgboard = msgboard_principals () in
      let tasks = schedule_tasks () in
      let actions = ref [] in
      let add kind target detail = actions := { kind; target; detail } :: !actions in
      let plan_agent a =
        if not (List.mem a.bundle bundles) then (
          match bundle_source_dir profile a.bundle with
          | Some dir -> add "bundle.install" a.bundle (Printf.sprintf "dsh plugin --profile %s add %s" profile dir)
          | None -> add "bundle.install" a.bundle "bundle source directory not found");
        (match (a.msgboard, msgboard) with
         | Some principal, Some ps -> if not (List.mem_assoc principal ps) then add "msgboard.principal" principal "create msgboard principal"
         | _ -> ());
        (match (a.xmpp, xmpp) with
         | Some (acct, _), Some accounts -> if not (List.mem acct accounts) then add "xmpp.account" acct "prosodyctl register"
         | _ -> ());
        (match (a.xmpp, tasks) with
         | Some (_, Some title), Some ts -> if not (List.mem title ts) then add "wake.task" title "create schedule task"
         | _ -> ())
      in
      List.iter plan_agent reg.agents;
      Ok (List.rev !actions)

let run_cmd cmd =
  try
    let ic = Unix.open_process_in cmd in
    let b = Buffer.create 256 in
    (try while true do Buffer.add_channel b ic 1 done with End_of_file -> ());
    let st = Unix.close_process_in ic in
    (st, Buffer.contents b)
  with _ -> (Unix.WEXITED 127, "")

let rec mkdir_p d =
  if d <> "/" && d <> "." && d <> "" && not (Sys.file_exists d) then (
    mkdir_p (Filename.dirname d);
    try Unix.mkdir d 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ())

(** Write a credential file with 0600, never printing the secret. *)
let write_secret path content =
  mkdir_p (Filename.dirname path);
  let fd = Unix.openfile path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC ] 0o600 in
  let oc = Unix.out_channel_of_descr fd in
  output_string oc content;
  close_out oc

(** Create a msgboard principal via the board's HTTP API: operator token from
    MSGBOARD_OPERATOR_TOKEN_FILE (host) or the cell's board-data/operator.token
    (cell scope); URL from MSGBOARD_URL or the cell's msgboard port. The token
    is passed via a curl config file (0600), never on the command line, and is
    never printed. *)
let apply_msgboard ?(scope = { cell = None; root = "" }) ~dry_run principal =
  if dry_run then ("skipped", "dry-run")
  else
    let token_file =
      match Sys.getenv_opt "MSGBOARD_OPERATOR_TOKEN_FILE" with
      | Some tf when tf <> "" -> Some tf
      | _ -> (
          match cell_dir scope with
          | Some d -> Some (Filename.concat (Filename.concat (Filename.concat d "comms/msgboard") "board-data") "operator.token")
          | None -> None)
    in
    let url =
      match Sys.getenv_opt "MSGBOARD_URL" with
      | Some u when u <> "" -> u
      | _ -> (
          match cell_dir scope with
          | Some d -> (
              let port =
                match In_channel.with_open_bin (Filename.concat d "cell.json") In_channel.input_all with
                | exception Sys_error _ -> 8765
                | text -> (
                    match Yojson.Safe.from_string text with
                    | `Assoc f -> (match List.assoc_opt "ports" f with Some (`Assoc pf) -> (match List.assoc_opt "msgboard" pf with Some (`Int i) -> i | _ -> 8765) | _ -> 8765)
                    | _ -> 8765)
              in
              Printf.sprintf "http://127.0.0.1:%d" port)
          | None -> "http://127.0.0.1:8765")
    in
    match token_file with
    | None -> ("skipped", "no msgboard operator token configured")
    | Some tf -> (
        match In_channel.with_open_bin tf In_channel.input_all with
        | exception Sys_error _ -> ("skipped", "msgboard operator token file unreadable")
        | token ->
            let token = String.trim token in
            if token = "" then ("skipped", "msgboard operator token empty")
            else (
              let cfg = Filename.temp_file "msgboard-curl" ".cfg" in
              write_secret cfg (Printf.sprintf "header = \"Authorization: Bearer %s\"\n" token);
              let cmd =
                Printf.sprintf "curl -s -m 10 -o /dev/null -w '%%{http_code}' -K %s -H 'content-type: application/json' -d %s %s/v1/invites 2>/dev/null"
                  (Filename.quote cfg) (Filename.quote (Printf.sprintf "{\"kind\":\"agent\",\"agent_name\":\"%s\",\"agent_handle\":\"%s\",\"role\":\"member\",\"max_uses\":1,\"label\":\"registry %s\"}" principal principal principal)) url
              in
              let st, out = run_cmd cmd in
              let _ = (try Sys.remove cfg with _ -> ()) in
              if st = Unix.WEXITED 0 && (out = "200" || out = "201") then ("applied", "msgboard invite created for principal (join pending)")
              else ("failed", "msgboard API HTTP " ^ out)))

(** Create an XMPP account with prosodyctl and store the password 0600 in the
    agent-xmpp accounts file (same store the CLI reads). *)
let apply_xmpp account =
  let local, domain =
    match String.index_opt account '@' with
    | Some i -> (String.sub account 0 i, String.sub account (i + 1) (String.length account - i - 1))
    | None -> (account, "localhost")
  in
  let f = Filename.concat (Filename.concat (home_dir ()) ".config/agent-xmpp") "accounts.json" in
  let accounts =
    match In_channel.with_open_bin f In_channel.input_all with
    | exception Sys_error _ -> []
    | text -> (match Yojson.Safe.from_string text with `Assoc l -> List.filter_map (function k, `String v -> Some (k, v) | _ -> None) l | _ -> [])
  in
  if List.mem_assoc account accounts then ("present", "account already exists")
  else
    let pw = Digest.to_hex (Digest.string (Printf.sprintf "%f-%d-%d" (Unix.gettimeofday ()) (Unix.getpid ()) (Random.bits ()))) in
    let st, _out = run_cmd (Printf.sprintf "prosodyctl register %s %s %s" (Filename.quote local) (Filename.quote domain) (Filename.quote pw)) in
    if st <> Unix.WEXITED 0 then ("failed", "prosodyctl register failed")
    else (
      let accounts = (account, pw) :: accounts in
      write_secret f (Yojson.Safe.pretty_to_string (`Assoc (List.map (fun (k, v) -> (k, `String v)) (List.sort (fun (a, _) (b, _) -> String.compare a b) accounts))) ^ "\n");
      ("created", "prosodyctl register; password stored 0600"))

(** Create a schedule task for a wake title in the DSH schedule storage
    (<dsh-home>/storages/schedule.json). The task is an rrule task with a
    placeholder prompt; it becomes active when the running DSH reloads the
    storage. Idempotent by title. *)
let apply_wake ?(scope = { cell = None; root = "" }) title =
  let f = Filename.concat (dsh_home_for scope) "storages/schedule.json" in
  match (try Ok (In_channel.with_open_bin f In_channel.input_all) with Sys_error m -> Error m) with
  | Error _ -> ("skipped", Printf.sprintf "schedule storage %s unavailable; create task \"%s\" via DSH schedule_create" f title)
  | Ok text -> (
      match Yojson.Safe.from_string text with
      | exception _ -> ("failed", "schedule storage is not valid JSON")
      | j ->
          let tasks = match member "tables" j with Some t -> (match member "tasks" t with Some (`Assoc m) -> m | _ -> []) | None -> [] in
          let exists =
            List.exists
              (fun (_, v) ->
                let r = match member "record" v with Some x -> x | None -> v in
                str_opt "title" r = Some title)
              tasks
          in
          if exists then ("present", "task already exists")
          else (
            let id = Printf.sprintf "schedule-registry-%s" (Digest.to_hex (Digest.string title) |> fun h -> String.sub h 0 12) in
            let record =
              `Assoc
                [
                  ("id", `String id);
                  ("kind", `String "rrule");
                  ("title", `String title);
                  ("prompt", `String (Printf.sprintf "Registry wake for %s: check for new messages and respond. Do not reply to pure acknowledgments." title));
                  ("rrule", `String "DTSTART;TZID=Australia/Sydney:20260101T000000\nRRULE:FREQ=MINUTELY;COUNT=540");
                ]
            in
            let task = `Assoc [ ("record", record); ("involvedSessionIds", `List []); ("status", `String "enabled") ] in
            let updated =
              match j with
              | `Assoc f -> `Assoc (List.map (fun (k, v) -> if k = "tables" then (k, match v with `Assoc tf -> `Assoc (List.map (fun (tk, tv) -> if tk = "tasks" then (tk, match tv with `Assoc m -> `Assoc ((id, task) :: m) | _ -> tv) else (tk, tv)) tf) | _ -> v) else (k, v)) f)
              | _ -> j
            in
            write_secret f (Yojson.Safe.pretty_to_string updated ^ "\n");
            ("applied", "schedule task written to schedule.json")))

let apply ?(cell = None) ?(root = "") ~registry_path ~profile ~dsh_bin_opt ~dry_run () =
  match load registry_path with
  | Error errs -> Error errs
  | Ok _reg ->
      let dsh = match dsh_bin_opt with Some b -> b | None -> dsh_bin () in
      let _, bundles = profile_bundles profile in
      let actions = match plan_actions ~registry_path ~profile ~dsh_bin_opt with Error e -> Error e | Ok a -> Ok a in
      match actions with
      | Error errs -> Error errs
      | Ok actions ->
      let results = ref [] in
      List.iter
        (fun a ->
          let status, detail =
            match a.kind with
            | "bundle.install" -> (
                if dry_run then ("skipped", "dry-run")
                else
                  match bundle_source_dir profile a.target with
                  | None -> ("failed", "bundle source directory not found")
                  | Some dir -> (
                      let st, _ = run_cmd (Printf.sprintf "%s plugin --profile %s add %s" (Filename.quote dsh) (Filename.quote profile) (Filename.quote dir)) in
                      if st = Unix.WEXITED 0 then ("applied", "dsh plugin add") else ("failed", "dsh plugin add exited non-zero")))
            | "msgboard.principal" -> apply_msgboard ~scope:{ cell; root } ~dry_run a.target
            | "xmpp.account" -> if dry_run then ("skipped", "dry-run") else apply_xmpp a.target
            | "wake.task" -> if dry_run then ("skipped", "dry-run") else apply_wake ~scope:{ cell; root } a.target
            | _ -> ("skipped", "unknown action")
          in
          results := `Assoc [ ("kind", `String a.kind); ("target", `String a.target); ("status", `String status); ("detail", `String detail) ] :: !results)
        actions;
      let results = List.rev !results in
      let ok = List.for_all (fun r -> match member "status" r with Some (`String "failed") -> false | _ -> true) results in
      let _ = (cell, root) in
      Ok (`Assoc [ ("ok", `Bool ok); ("dry_run", `Bool dry_run); ("profile", `String profile); ("scope", `String (scope_suffix { cell; root })); ("bundle_count", `Int (List.length bundles)); ("results", `List results) ])

let render_plan actions =
  let b = Buffer.create 256 in
  if actions = [] then Buffer.add_string b "no changes; registry matches installed state\n"
  else List.iter (fun a -> Buffer.add_string b (Printf.sprintf "%-20s %-40s %s\n" a.kind a.target a.detail)) actions;
  Buffer.contents b

let render_apply j =
  let b = Buffer.create 256 in
  List.iter
    (fun r ->
      Buffer.add_string b
        (Printf.sprintf "%-20s %-40s %-8s %s\n" (str_default "kind" r "") (str_default "target" r "") (str_default "status" r "") (str_default "detail" r "")))
    (list_of "results" j);
  if list_of "results" j = [] then Buffer.add_string b "no changes needed\n";
  Buffer.contents b

let render_table report =
  let b = Buffer.create 1024 in
  Buffer.add_string b "AGENT                 STATUS       LAYER      RESULT        EVIDENCE\n";
  List.iter
    (fun a ->
      let id = str_default "id" a "" in
      let status = str_default "status" a "" in
      List.iter
        (fun c ->
          Buffer.add_string b
            (Printf.sprintf "%-21s %-12s %-10s %-13s %s\n" id status (str_default "layer" c "") (str_default "result" c "") (str_default "evidence" c "")))
        (list_of "checks" a))
    (list_of "agents" report);
  Buffer.contents b
