(** P2 top-level identity resolution. *)

let run ~root ~session =
  let runtime = Paths.runtime_of_root root in
  let host_id = match Sys.getenv_opt "AGENTCTL_HOST" with Some h when String.trim h <> "" -> `String (String.trim h) | _ -> `Null in
  let svc_env = match Sys.getenv_opt "AGENT_SERVICE_ACCOUNT" with Some v when String.trim v <> "" -> Some (String.trim v) | _ -> None in
  let base = [ ("host_id", host_id); ("root", `String root); ("runtime", `String runtime); ("uid", `Int (Unix.geteuid ())) ] in
  let resolved = match session with Some sid -> (match State_store.read_session runtime sid with Ok x -> Some x | Error _ -> None) | None -> (match Session_store.newest_session_id runtime with Some sid -> (match State_store.read_session runtime sid with Ok x -> Some x | Error _ -> None) | None -> None) in
  match resolved with
  | None -> `Assoc (base @ [ ("session", `Null); ("service_account", match svc_env with Some v -> `String v | None -> `Null) ])
  | Some (sid, data) ->
      let svc = match Json_util.string_opt "service_account" data with Some a when a <> "" -> Some a | _ -> svc_env in
      let fields =
        base
        @ [
            ("session", `String sid);
            ("status", match Json_util.member "status" data with Some v -> v | None -> `Null);
            ("service_account", match svc with Some a -> `String a | None -> `Null);
            ("network_mode", `String (Json_util.string_default "network_mode" data "host"));
            ("fail_closed", `Bool (Json_util.bool_default "fail_closed" data false));
            ("cua_mode", `String (Json_util.string_default "cua_mode" data "standard"));
          ]
      in
      `Assoc fields
