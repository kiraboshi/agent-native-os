(** Pure controller identity response contracts. *)

let no_session ~root ~runtime ~uid ~host_id ~service_account =
  `Assoc
    [
      ("host_id", match host_id with Some h -> `String h | None -> `Null);
      ("root", `String root);
      ("runtime", `String runtime);
      ("uid", `Int uid);
      ("session", `Null);
      ("service_account", match service_account with Some a -> `String a | None -> `Null);
    ]

let with_session ~root ~runtime ~uid ~host_id ~(session : Yojson.Safe.t) ~service_account =
  let sid = Json_util.string_default "id" session "" in
  let status = match Json_util.member "status" session with Some v -> v | None -> `Null in
  let fields =
    [
      ("host_id", match host_id with Some h -> `String h | None -> `Null); ("root", `String root); ("runtime", `String runtime); ("uid", `Int uid);
      ("session", `String sid); ("status", status); ("service_account", match service_account with Some a -> `String a | None -> `Null);
      ("network_mode", `String (Json_util.string_default "network_mode" session "host"));
      ("fail_closed", `Bool (Json_util.bool_default "fail_closed" session false));
      ("cua_mode", `String (Json_util.string_default "cua_mode" session "standard"));
    ]
  in
  `Assoc fields

let uid_gid_fields ~uid_gid = match uid_gid with Some (u, g) -> [ ("uid_gid", `List [ `Int u; `Int g ]) ] | None -> []
let service_account_error ~message = `Assoc [ ("service_account_error", `String message) ]
let identity_exit = 0
