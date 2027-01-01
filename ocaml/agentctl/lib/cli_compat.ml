(** Normalize Python agentctl argv into the OCaml cmdliner subcommand form.

The Python CLI accepted global options before the subcommand and placed the
cell id either positionally after an action/sub-action or via `--id`. The
OCaml CLI uses explicit subcommands with the cell id as a positional argument.
This module rewrites the common forms so the OCaml binary is a drop-in.
*)

let is_cell_id s = String.length s = 10 && String.starts_with ~prefix:"c-" s
let is_flag s = String.length s >= 2 && s.[0] = '-'
let global_opts = [ "--host"; "--root"; "--runtime-dir"; "--stage-dir" ]

let take_globals argv =
  let rec go acc = function
    | [] -> (List.rev acc, [])
    | "--json" :: rest -> go acc rest
    | "--stage-dir" :: v :: rest -> Unix.putenv "AGENTCTL_STAGE_DIR" v; go acc rest
    | a :: rest when String.starts_with ~prefix:"--stage-dir=" a ->
        Unix.putenv "AGENTCTL_STAGE_DIR" (String.sub a 12 (String.length a - 12)); go acc rest
    | opt :: v :: rest when List.mem opt global_opts -> go ((opt, v) :: acc) rest
    | opt :: rest when List.mem opt global_opts -> go ((opt, "") :: acc) rest
    | rest -> (List.rev acc, rest)
  in
  go [] argv

let value_flags =
  [
    "--name"; "--only"; "--spec"; "--confirm"; "--out"; "--to"; "--online-timeout";
    "--xmpp"; "--gap-timeout"; "--mirror-socket"; "--bridge-socket"; "--timeout";
    "--text"; "--session"; "--mode"; "--interval"; "--cell"; "--bridge-key";
    "--root"; "--host"; "--runtime-dir"; "--stage-dir"; "--display"; "--cdp-port";
    "--http-port"; "--service-account"; "--network"; "--account"; "--id";
    "--network-policy"; "--display-base"; "--port-base"; "--stage-dir"; "--action";
    "--detail"; "--ttl"; "--agent"; "--args-json"; "--screenshot-out"; "--to"; "--out";
    "--max-ticks"; "--network-policy"; "--fs-grant"; "--device-grant"; "--env";
    "--sandbox-config"; "--duration"; "--fps"; "--size"; "--preset"; "--crf"; "--threads";
  ]

let split_positionals_flags args =
  let rec go pos flags = function
    | [] -> (List.rev pos, List.rev flags)
    | a :: v :: rest when List.mem a value_flags -> go pos (v :: a :: flags) rest
    | a :: rest when is_flag a -> go pos (a :: flags) rest
    | a :: rest -> go (a :: pos) flags rest
  in
  go [] [] args

let normalize argv =
  let globals, rest = take_globals argv in
  (* `--host h` selects <root>/hosts/h (Python configure_host semantics). *)
  let host_opt = List.find_opt (fun (k, _) -> k = "--host") globals in
  let root_opt = List.find_opt (fun (k, _) -> k = "--root") globals in
  let globals =
    match host_opt with
    | None -> globals
    | Some (_, h) ->
        if h <> "" then Unix.putenv "AGENTCTL_HOST" h;
        let base =
          match root_opt with
          | Some (_, r) when r <> "" -> r
          | _ -> (match Sys.getenv_opt "AGENTCTL_ROOT" with Some v when String.trim v <> "" -> String.trim v | _ -> Sys.getcwd ())
        in
        let new_root = Filename.concat (Filename.concat base "hosts") h in
        ("--root", new_root) :: List.filter (fun (k, _) -> k <> "--host" && k <> "--root") globals
  in
  let global_args = List.concat_map (fun (k, v) -> if v = "" then [ k ] else [ k; v ]) globals in
  let rest = List.map (fun a -> if a = "--n" then "-n" else a) rest in
  match rest with
  | "cell" :: action :: tail ->
      (* Pull the cell id out of `--id X`, `--id=X` or a positional c-xxxxxxxx. *)
      let id = ref None in
      let rec extract = function
        | [] -> []
        | "--id" :: v :: r -> id := Some v; extract r
        | a :: r when String.starts_with ~prefix:"--id=" a ->
            id := Some (String.sub a 5 (String.length a - 5)); extract r
        | a :: r when !id = None && is_cell_id a -> id := Some a; extract r
        | a :: r -> a :: extract r
      in
      let cleaned = extract tail in
      let sub_actions_for action =
        match action with
        | "comms" -> [ "start"; "stop"; "status"; "snapshot"; "register"; "audit"; "shared-vhost"; "shared-vhost-lifecycle"; "msgboard-start"; "msgboard-stop" ]
        | "dsh" -> [ "init"; "start"; "stop"; "session"; "prompt" ]
        | "quota" -> [ "show"; "reset"; "proxy"; "proxy-stop" ]
        | "mirror" -> [ "status"; "listen" ]
        | "bridge" -> [ "status"; "start"; "listen"; "drain" ]
        | "audit" -> [ "verify" ]
        | "evidence" -> [ "collect" ]
        | _ -> []
      in
      let subs = sub_actions_for action in
      let sub, rest_args =
        match cleaned with
        | "proxy" :: "stop" :: r when action = "quota" -> (Some "proxy-stop", r)
        | s :: r when List.mem s subs -> (Some s, r)
        | _ -> (None, cleaned)
      in
      let pass_through_actions = [ "quota"; "mirror" ] in
      let base =
        match action with
        | "quota" -> [ "cell"; "quota" ]
        | "mirror" -> [ "cell"; "mirror" ]
        | "comms" | "dsh" | "bridge" -> (
            match sub with Some s -> [ "cell"; action; s ] | None -> [ "cell"; action ])
        | _ -> [ "cell"; action ]
      in
      let rest_args = if List.mem action pass_through_actions then cleaned else rest_args in
      (* cell provision flags -> --mode *)
      let rest_args =
        if action = "provision" then
          let mode = ref None in
          let rec scan = function
            | [] -> ()
            | "--check" :: r -> mode := Some "check"; scan r
            | "--apply" :: r -> mode := Some "apply"; scan r
            | "--uninstall" :: r -> mode := Some "uninstall"; scan r
            | _ :: r -> scan r
          in
          scan rest_args;
          match !mode with
          | Some m -> [ "--mode"; m ] @ List.filter (fun a -> a <> "--check" && a <> "--apply" && a <> "--uninstall") rest_args
          | None -> rest_args
        else rest_args
      in
      let before_dashdash, after_dashdash =
        match List.find_index (fun a -> a = "--") rest_args with
        | Some i -> (List.filteri (fun j _ -> j < i) rest_args, List.filteri (fun j _ -> j > i) rest_args)
        | None -> (rest_args, [])
      in
      let pos, flags = split_positionals_flags before_dashdash in
      let pos = match !id with Some v -> pos @ [ v ] | None -> pos in
      if action = "exec" then base @ pos @ flags @ global_args @ [ "--" ] @ after_dashdash
      else if action = "bridge" then
        let extra = match !id with Some v -> [ "--cell"; v ] | None -> [] in
        base @ pos @ flags @ extra @ global_args
      else base @ pos @ flags @ global_args
  | "exec" :: tail ->
      let id = ref None in
      let timeout = ref None in
      let rec extract acc = function
        | [] -> List.rev acc
        | "--" :: r -> List.rev acc @ r
        | "--session" :: v :: r -> id := Some v; extract acc r
        | a :: r when String.starts_with ~prefix:"--session=" a ->
            id := Some (String.sub a 10 (String.length a - 10)); extract acc r
        | "--timeout" :: v :: r -> timeout := Some v; extract acc r
        | a :: r when String.starts_with ~prefix:"--timeout=" a ->
            timeout := Some (String.sub a 10 (String.length a - 10)); extract acc r
        | a :: r -> extract (a :: acc) r
      in
      let cmd = extract [] tail in
      let id_args = match !id with Some v -> [ v ] | None -> [] in
      let to_args = match !timeout with Some v -> [ "--timeout"; v ] | None -> [] in
      [ "exec" ] @ id_args @ cmd @ to_args @ global_args
  | "approve" :: "request" :: tail ->
      let action = ref None in
      let detail = ref None in
      let rest = ref [] in
      let rec extract = function
        | [] -> ()
        | "--action" :: v :: r -> action := Some v; extract r
        | a :: r when String.starts_with ~prefix:"--action=" a ->
            action := Some (String.sub a 9 (String.length a - 9)); extract r
        | "--detail" :: v :: r -> detail := Some v; extract r
        | a :: r when String.starts_with ~prefix:"--detail=" a ->
            detail := Some (String.sub a 9 (String.length a - 9)); extract r
        | a :: r -> rest := a :: !rest; extract r
      in
      extract tail;
      let pos = (match !action with Some v -> [ v ] | None -> []) @ (match !detail with Some v -> [ v ] | None -> []) in
      [ "approve"; "request" ] @ pos @ List.rev !rest @ global_args
  | "host" :: action :: tail ->
      let id = ref None in
      let rec extract = function
        | [] -> []
        | "--id" :: v :: r -> id := Some v; extract r
        | a :: r when String.starts_with ~prefix:"--id=" a ->
            id := Some (String.sub a 5 (String.length a - 5)); extract r
        | a :: r -> a :: extract r
      in
      let cleaned = extract tail in
      let pos, flags = split_positionals_flags cleaned in
      let pos = match !id with Some v -> pos @ [ v ] | None -> pos in
      [ "host"; action ] @ pos @ flags @ global_args
  | "task" :: tail ->
      let id = ref None in
      let rec extract = function
        | [] -> []
        | "--session" :: v :: r -> id := Some v; extract r
        | a :: r when String.starts_with ~prefix:"--session=" a ->
            id := Some (String.sub a 10 (String.length a - 10)); extract r
        | a :: r -> a :: extract r
      in
      let cleaned = extract tail in
      let pos, flags = split_positionals_flags cleaned in
      let pos = match !id with Some v -> pos @ [ v ] | None -> pos in
      [ "task" ] @ pos @ flags @ global_args
  | "evidence" :: "collect" :: tail ->
      let id = ref None in
      let rec extract = function
        | [] -> []
        | "--session" :: v :: r -> id := Some v; extract r
        | a :: r when String.starts_with ~prefix:"--session=" a ->
            id := Some (String.sub a 10 (String.length a - 10)); extract r
        | a :: r -> a :: extract r
      in
      let cleaned = extract tail in
      let pos, flags = split_positionals_flags cleaned in
      let pos = match !id with Some v -> pos @ [ v ] | None -> pos in
      [ "evidence" ] @ pos @ flags @ global_args
  | ("create" | "start" | "stop" | "destroy" | "status" | "list" as verb) :: tail ->
      let id = ref None in
      let rec extract = function
        | [] -> []
        | "--session" :: v :: r -> id := Some v; extract r
        | a :: r when String.starts_with ~prefix:"--session=" a ->
            id := Some (String.sub a 10 (String.length a - 10)); extract r
        | a :: r when !id = None && is_cell_id a -> id := Some a; extract r
        | a :: r -> a :: extract r
      in
      let cleaned = extract tail in
      let pos, flags = split_positionals_flags cleaned in
      let pos = match !id with Some v -> pos @ [ v ] | None -> pos in
      [ "session"; verb ] @ pos @ flags @ global_args
  | _ -> rest @ global_args
