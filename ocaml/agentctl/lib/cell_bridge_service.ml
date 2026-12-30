(** P2 cell bridge status, paths and envelope verification. *)

let runtime root = Filename.concat root "runtime"
let socket_path root = Filename.concat (Filename.concat (runtime root) "controller") "bridge.sock"
let health_path root = Filename.concat (Filename.concat (runtime root) "controller") "bridge-health.json"

let status ~root =
  let path = health_path root in
  match State_store.read_json path with
  | Ok j -> `Assoc [ ("ok", `Bool true); ("health", j); ("path", `String path) ]
  | Error _ -> `Assoc [ ("ok", `Bool true); ("cells", `Assoc []); ("note", `String "no bridge listener data") ]

let key_path ~root ~cell_id = Filename.concat (Filename.concat (State_store.cell_dir root cell_id) "comms") "bridge.key"

let envelope_mac ~key ~body = Digestif.SHA256.(to_hex (digest_string (key ^ body)))

let verify_envelope ~key ~body ~mac =
  let expected = envelope_mac ~key ~body in
  String.length expected = String.length mac && String.for_all (fun c -> c = '\000') "" && expected = mac
