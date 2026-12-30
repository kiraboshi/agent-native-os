(** Pure comms/DSH stop and fleet registry state contracts. *)

let comms_stop_status current = if current = "active" then "stopped" else current

let comms_stop_response ~cell_id ~stopped = `Assoc [ ("ok", `Bool true); ("cell", `String cell_id); ("stopped", `Bool stopped) ]

let comms_status ~cell_id ~isolated ~c2s ~mport ~p_open ~m_open ~msgboard_health =
  let mb = [ ("port", `Int mport); ("open", `Bool m_open) ] @ (match msgboard_health with Some h -> [ ("health", h) ] | None -> []) in
  `Assoc
    [
      ("cell", `String cell_id);
      ("isolated", `Bool isolated);
      ("prosody", `Assoc [ ("port", `Int c2s); ("open", `Bool p_open) ]);
      ("msgboard", `Assoc mb);
    ]

let dsh_stop_response ~pid = `Assoc [ ("ok", `Bool true); ("stopped", match pid with Some p -> `Int p | None -> `Null) ]

let fleet_record ~cell : Yojson.Safe.t =
  let cid = Json_util.string_default "id" cell "" in
  let xmpp = match Json_util.member "xmpp" cell with Some v -> v | None -> `Assoc [] in
  `Assoc
    [
      ("id", `String cid);
      ("tier", `String (Json_util.string_default "tier" cell "same-uid"));
      ("domain", `String (Json_util.string_default "domain" xmpp ""));
      ("port_base", `Int (Json_util.int_default "port_base" cell 0));
      ("display_base", `Int (Json_util.int_default "display_base" cell 0));
      ("registered_at", `String "1970-01-01T00:00:00Z");
    ]

let fleet_registry ~existing ~(cell : Yojson.Safe.t) =
  let cid = Json_util.string_default "id" cell "" in
  let cells = match existing with Some (`Assoc f) -> (match List.assoc_opt "cells" f with Some (`Assoc c) -> c | _ -> []) | _ -> [] in
  let cells = (cid, fleet_record ~cell) :: List.remove_assoc cid cells in
  `Assoc [ ("version", `Int 1); ("cells", `Assoc cells) ]

let fleet_registry_path runtime = Filename.concat (Filename.concat runtime "cells") "fleet.json"
