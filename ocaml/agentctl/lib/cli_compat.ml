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
  let global_args = List.concat_map (fun (k, v) -> if v = "" then [ k ] else [ k; v ]) globals in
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
      let pos, flags = split_positionals_flags rest_args in
      let pos = match !id with Some v -> pos @ [ v ] | None -> pos in
      base @ pos @ flags @ global_args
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
