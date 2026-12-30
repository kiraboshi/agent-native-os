(** P2 top-level identity resolution. *)

let run ~root ~session =
  let runtime = Filename.concat root "runtime" in
  let base = [ ("host_id", `Null); ("root", `String root); ("runtime", `String runtime); ("uid", `Int (Unix.geteuid ())) ] in
  match session with
  | None -> `Assoc (base @ [ ("session", `Null) ])
  | Some sid -> (
      match State_store.read_session runtime sid with
      | Error _ -> `Assoc (base @ [ ("session", `Null) ])
      | Ok (_, data) ->
          `Assoc
            (base
            @ [
                ("session", `String sid);
                ("status", match Json_util.member "status" data with Some v -> v | None -> `Null);
                ("network_mode", `String (Json_util.string_default "network_mode" data "host"));
                ("fail_closed", `Bool (Json_util.bool_default "fail_closed" data false));
                ("cua_mode", `String (Json_util.string_default "cua_mode" data "standard"));
              ]))
