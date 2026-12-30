(** Pure cell bootstrap step selection and doctor checks. *)

let default_steps = [ "quota"; "comms"; "dsh"; "seed"; "register" ]

let selected_steps ~only =
  match only with
  | None -> default_steps
  | Some csv ->
      csv |> String.split_on_char ',' |> List.map String.trim |> List.filter (fun s -> s <> "")

let wants steps step = List.mem step steps

let bootstrap_ok ~steps =
  `Assoc [ ("ok", `Bool true); ("steps", `List (List.map (fun s -> `String s) steps)) ]

let bootstrap_failed ~step ~error ~code =
  Json_util.error code (Printf.sprintf "bootstrap failed at step %s: %s" step error)

let bootstrap_status_json ~cell_id = `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("status", `String "active") ]

let doctor_checks ~checks =
  let required_ok = List.for_all (fun c -> if Json_util.bool_default "required" c true then Json_util.bool_default "ok" c false else true) checks in
  `Assoc [ ("ok", `Bool required_ok); ("checks", `List checks) ]

let doctor_check ~name ~ok ~detail ~required =
  `Assoc [ ("name", `String name); ("ok", `Bool ok); ("detail", `String detail); ("required", `Bool required) ]

let bootstrap_env ~c2s ~domain ~config_dir =
  [
    ("AGENT_XMPP_HOST", "127.0.0.1");
    ("AGENT_XMPP_PORT", string_of_int c2s);
    ("AGENT_XMPP_DOMAIN", domain);
    ("AGENT_XMPP_CONFIG_DIR", config_dir);
    ("AGENT_XMPP_NAME", "cell-controller");
  ]

let seed_prompt ~cell_id =
  Printf.sprintf "cell %s bootstrap: read your cell-lead role in .dsh/agents/roles/, then post cell.online to the msgboard" cell_id
