(** Agent System DSL command service: validate / build / inspect / check.
    Mirrors the dsh-agent-system-dsl CLI (bin/agent-dsl.js, src/fs.js,
    src/runtime-check.js) with the pure OCaml compiler. *)

let make_error code path message = `Assoc [ ("code", `String code); ("path", `String path); ("message", `String message) ]

let err_json code path message = make_error code path message

let io_error path message = err_json "E_IO" path message

let read_file path =
  try Ok (In_channel.with_open_bin path In_channel.input_all)
  with Sys_error msg -> Error (io_error path ("cannot read " ^ path ^ ": " ^ msg))

let rec mkdir_p d =
  if d <> "/" && d <> "." && d <> "" && not (Sys.file_exists d) then (
    mkdir_p (Filename.dirname d);
    try Unix.mkdir d 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ())

let write_file path content =
  try
    mkdir_p (Filename.dirname path);
    let oc = open_out_bin path in
    output_string oc content;
    close_out oc;
    Ok ()
  with
  | Sys_error msg -> Error (io_error path ("cannot write " ^ path ^ ": " ^ msg))
  | Unix.Unix_error (e, fn, arg) -> Error (io_error path (Printf.sprintf "cannot write %s: %s (%s %s)" path (Unix.error_message e) fn arg))

let load_manifest_text text =
  match Dsl_yaml.load text with
  | Ok raw -> Ok raw
  | Error errs -> Error errs

let load_manifest_file path =
  match read_file path with
  | Error e -> Error [ e ]
  | Ok text -> load_manifest_text text

(** Load hand-written skill sources from <manifest dir>/skills/<name>/SKILL.md. *)
let load_skill_sources dir model =
  let roles = match Dsl_validate.field "roles" model with Some (`Assoc f) -> f | _ -> [] in
  let names =
    List.concat_map (fun (_, r) -> List.filter_map (function `String s -> Some s | _ -> None) (Dsl_validate.arr (Option.value ~default:(`List []) (Dsl_validate.field "skills" r)))) roles
    |> List.sort_uniq String.compare
  in
  List.filter_map
    (fun name ->
      let file = Filename.concat (Filename.concat dir name) "SKILL.md" in
      match read_file file with Ok text -> Some (name, text) | Error _ -> None)
    names

let compile_file manifest_path =
  match load_manifest_file manifest_path with
  | Error errs -> Error errs
  | Ok raw -> (
      match Dsl_validate.normalize raw with
      | Error errs -> Error errs
      | Ok model ->
          let sources =
            if Dsl_validate.str_opt (Option.value ~default:`Null (Dsl_validate.field "mode" model)) = Some "minimal" then []
            else load_skill_sources (Filename.concat (Filename.dirname manifest_path) "skills") model
          in
          Dsl_compile.compile raw ~skill_sources:sources ())

let files_of = function `Assoc f -> List.filter_map (fun (k, v) -> match v with `String s -> Some (k, s) | _ -> None) f | _ -> []

let write_bundle files out_dir =
  List.fold_left
    (fun acc (name, content) ->
      match acc with
      | Error _ as e -> e
      | Ok () ->
          if String.contains name '\000' then Ok ()
          else match write_file (Filename.concat out_dir name) content with Ok () -> Ok () | Error e -> Error e)
    (Ok ()) files

let cmd_validate manifest_path =
  match load_manifest_file manifest_path with
  | Error errs -> (false, errs, None)
  | Ok raw -> (
      match Dsl_validate.validate raw with
      | Ok () -> (true, [], None)
      | Error errs -> (false, errs, None))

let cmd_inspect manifest_path =
  match load_manifest_file manifest_path with
  | Error errs -> (false, errs, None)
  | Ok raw -> (
      match Dsl_validate.normalize raw with
      | Ok model -> (true, [], Some model)
      | Error errs -> (false, errs, None))

(** Check the compiled bundle against a live DSH installation (read-only).
    Mirrors the core checks of runtime-check.js: emitted plugin rows exist in
    the composed profile dump, allowed tools have a provider row, engines.dsh
    accepts the runtime version. Returns a list of {code,path,message,level}. *)
let dsh_home_dir () = match Sys.getenv_opt "DSH_HOME" with Some h when h <> "" -> h | _ -> Filename.concat (try Sys.getenv "HOME" with Not_found -> "") ".dsh"

(** Minimal semver caret/range check for engines.dsh (mirrors runtime-check.js). *)
let parse_semver v =
  let core = match String.index_opt v '-' with Some i -> String.sub v 0 i | None -> v in
  match String.split_on_char '.' core with
  | [ a; b; c ] -> (match (int_of_string_opt a, int_of_string_opt b, int_of_string_opt c) with Some x, Some y, Some z -> Some (x, y, z) | _ -> None)
  | _ -> None

let satisfies_caret range version =
  let r = String.trim range in
  let base = if String.length r > 0 && r.[0] = '^' then String.sub r 1 (String.length r - 1) else r in
  match (parse_semver base, parse_semver version) with
  | Some (bmaj, bmin, bpat), Some (vmaj, vmin, vpat) ->
      if bmaj <> vmaj then false
      else if bmaj = 0 then bmin = vmin && (bpat = vpat || vpat >= bpat)
      else (vmin > bmin || (vmin = bmin && vpat >= bpat))
  | _ -> false

(** Compare a compiled bundle with a live DSH installation (mirrors
    checkAgainstRuntime): emitted plugin packages must be shipped or installed
    in the profile, every allowed tool needs a provider, engines.dsh must
    accept the runtime version. *)
let check_with_dump files ~dump ~runtime_packages ~profile_pkgs ~runtime_version =
  let patch = try List.assoc "cordis.patch.yml" files with Not_found -> "" in
  let errors = ref [] in
  let warnings = ref [] in
  let re = Str.regexp "@[a-z0-9-]+\\(\\.[a-z0-9-]+\\)*\\/[a-z0-9-]*" in
  let names = ref [] in
  let rec scan pos =
    try
      let p = Str.search_forward re patch pos in
      names := Str.matched_string patch :: !names;
      scan (p + 1)
    with Not_found -> ()
  in
  scan 0;
  let shipped pkg = List.mem pkg runtime_packages || List.mem pkg profile_pkgs in
  List.iter
    (fun name ->
      if not (shipped name) then
        errors := err_json "E_RUNTIME_PACKAGE" ("runtime " ^ runtime_version) (Printf.sprintf "bundle row uses %s, which the installation does not ship" name) :: !errors)
    (List.sort_uniq String.compare !names);
  (match dump with
   | None | Some "" -> errors := err_json "E_RUNTIME_DUMP" "" "cannot read `dsh --dump-config` output" :: !errors
   | Some text ->
       List.iter
         (fun name ->
           if not (try ignore (Str.search_forward (Str.regexp_string name) text 0); true with Not_found -> false) then
             warnings := err_json "W_PLUGIN_NOT_FOUND" "" ("plugin package not present in the composed profile: " ^ name) :: !warnings)
         (List.sort_uniq String.compare !names));
  (* engines.dsh *)
  (match List.assoc_opt "package.json" files with
   | Some pkg ->
       (match Yojson.Safe.from_string pkg with
        | exception _ -> ()
        | `Assoc f -> (
            match List.assoc_opt "engines" f with
            | Some (`Assoc ef) -> (
                match List.assoc_opt "dsh" ef with
                | Some (`String range) ->
                    if not (satisfies_caret range runtime_version) then
                      errors := err_json "E_RUNTIME_ENGINE" "package.json engines.dsh" (Printf.sprintf "engines.dsh \"%s\" does not accept runtime %s" range runtime_version) :: !errors
                | _ -> ())
            | _ -> warnings := err_json "W_NO_ENGINE" "package.json" ("bundle declares no engines.dsh; install does not gate it against " ^ runtime_version) :: !warnings)
        | _ -> ())
   | None -> ());
  `Assoc [ ("ok", `Bool (!errors = [])); ("errors", `List !errors); ("warnings", `List !warnings) ]

let check_bundle manifest_path ~dsh_bin ~profile =
  match compile_file manifest_path with
  | Error errs -> Error errs
  | Ok files ->
      let files = files_of files in
      let dump =
        try
          let cmd = Printf.sprintf "%s --profile %s --dump-config 2>/dev/null" (Filename.quote dsh_bin) (Filename.quote profile) in
          let ic = Unix.open_process_in cmd in
          let b = Buffer.create 4096 in
          (try while true do Buffer.add_channel b ic 1 done with End_of_file -> ());
          let _ = Unix.close_process_in ic in
          Some (Buffer.contents b)
        with _ -> None
      in
      (* runtime packages: @deepseek-ai/* deps of the dsh package (best effort) *)
      let runtime_version =
        try
          let ic = Unix.open_process_in (Printf.sprintf "%s --version 2>/dev/null" (Filename.quote dsh_bin)) in
          let b = Buffer.create 64 in
          (try while true do Buffer.add_channel b ic 1 done with End_of_file -> ());
          ignore (Unix.close_process_in ic);
          let v = String.trim (Buffer.contents b) in
          if v = "" then "0.0.0" else v
        with _ -> "0.0.0"
      in
      let runtime_packages = ref [] in
      let profile_pkgs = ref [] in
      (try
         let pj = Filename.concat (Filename.concat (Filename.concat (dsh_home_dir ()) "profiles") profile) "package.json" in
         (match Yojson.Safe.from_string (In_channel.with_open_bin pj In_channel.input_all) with
          | `Assoc f -> (match List.assoc_opt "dependencies" f with Some (`Assoc d) -> profile_pkgs := List.map fst d | _ -> ())
          | _ -> ())
       with _ -> ());
      (* shipped packages: scan the dsh installation's node_modules/@deepseek-ai *)
      (try
         let bin = if Filename.is_relative dsh_bin then dsh_bin else dsh_bin in
         let _ = bin in
         let base = Filename.concat (Filename.concat (try Sys.getenv "HOME" with Not_found -> "") ".local/share/deepseek-harness/runtime") "lib/node_modules/@deepseek-ai" in
         let roots = [ base; Filename.concat base "dsh/node_modules/@deepseek-ai" ] in
         List.iter (fun rt -> if Sys.file_exists rt then Array.iter (fun e -> runtime_packages := ("@deepseek-ai/" ^ e) :: !runtime_packages) (Sys.readdir rt)) roots
       with _ -> ());
      Ok (check_with_dump files ~dump ~runtime_packages:!runtime_packages ~profile_pkgs:!profile_pkgs ~runtime_version)
