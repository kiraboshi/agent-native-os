(** P2 cell bridge status and socket path service. *)

let runtime root = Filename.concat root "runtime"
let socket_path root = Filename.concat (Filename.concat (runtime root) "controller") "bridge.sock"
let health_path root = Filename.concat (Filename.concat (runtime root) "controller") "bridge-health.json"

let status ~root =
  let path = health_path root in
  match State_store.read_json path with
  | Ok j -> `Assoc [ ("ok", `Bool true); ("health", j); ("path", `String path) ]
  | Error _ -> `Assoc [ ("ok", `Bool true); ("cells", `Assoc []); ("note", `String "no bridge listener data") ]

let key_path ~root ~cell_id = Filename.concat (Filename.concat (State_store.cell_dir root cell_id) "comms") "bridge.key"
