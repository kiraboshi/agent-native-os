(** Pure bridge signature and health contracts. *)

let body_fields = [ "cell_id"; "seq"; "hash"; "kind"; "payload"; "ts" ]

let envelope_body (env : Yojson.Safe.t) =
  match env with
  | `Assoc f -> `Assoc (List.map (fun k -> (k, match List.assoc_opt k f with Some v -> v | None -> `Null)) body_fields)
  | _ -> `Assoc []

let canonical_body env = Yojson.Safe.to_string (envelope_body env)

let sign ~key env =
  let blob = canonical_body env in
  let want = Digestif.SHA256.(to_hex (digest_string (key ^ blob))) in
  want

let verify ~key env =
  let sig_ = match Json_util.member "sig" env with Some (`String s) -> s | _ -> "" in
  String.equal (sign ~key env) sig_

let health_path runtime = Filename.concat (Filename.concat runtime "cells") "bridge-health.json"

let health_cell ~last_heartbeat ~age_seconds ~gap_timeout =
  `Assoc [ ("last_heartbeat", `Float last_heartbeat); ("age_seconds", `Float (Float.round age_seconds)); ("gap", `Bool (gap_timeout > 0.0 && age_seconds > gap_timeout)) ]

let health_view ~now ~gap_timeout ~last_hb =
  `Assoc
    [
      ("updated_at", `Float now);
      ("gap_timeout", `Float gap_timeout);
      ("cells", `Assoc (List.map (fun (cid, t) -> (cid, health_cell ~last_heartbeat:t ~age_seconds:(max 0.0 (now -. t)) ~gap_timeout)) last_hb));
    ]

let no_listener = `Assoc [ ("cells", `Assoc []); ("note", `String "no bridge listener data") ]
let bridge_socket_path runtime = Filename.concat (Filename.concat runtime "cells") "bridge.sock"
