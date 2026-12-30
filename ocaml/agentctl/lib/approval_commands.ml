(** State-only approval command views and stale-file expiration. *)

let list_pending ~runtime ~now =
  let rows =
    Approval_store.list_files runtime
    |> List.filter_map (fun name ->
           let id = Filename.chop_suffix name ".json" in
           match Approval_store.read_state runtime id with
           | Ok r when r.status = Approval.Pending && r.expires_at > now -> Some r
           | _ -> None)
  in
  Approval.list_view ~now rows

let expire_stale ~runtime ~now =
  let changed = ref 0 in
  List.iter
    (fun name ->
      let id = Filename.chop_suffix name ".json" in
      match Approval_store.read_state runtime id with
      | Ok r when r.status = Approval.Pending && r.expires_at <= now ->
          Approval_store.write_state runtime (Approval.expire r ~now:(string_of_float now));
          incr changed
      | _ -> ())
    (Approval_store.list_files runtime);
  !changed

let state_view ~runtime ~id =
  match Approval_store.read_state runtime id with
  | Ok r -> Ok (Approval.to_json r)
  | Error e -> Error e

let unknown_operation = Approval.protocol_error "unknown approval operation"
let peer_uid_error = Approval.protocol_error "peer uid not allowed"
