(** Persistent approval state files and path derivation. *)

let state_dir runtime = Filename.concat (Filename.concat runtime "controller") "approvals"
let state_path runtime id = Filename.concat (state_dir runtime) (id ^ ".json")

let socket_path runtime =
  let digest = Digestif.SHA256.(to_hex (digest_string runtime)) in
  "/tmp/agentctl-approval-" ^ String.sub digest 0 16 ^ ".sock"

let write_state runtime (r : Approval.request) =
  State_store.rec_mkdir (state_dir runtime);
  Unix.chmod (state_dir runtime) 0o700;
  let payload = match Approval.to_json r with
    | `Assoc f -> `Assoc (List.filter (fun (k, _) -> k <> "nonce") f)
    | j -> j
  in
  State_store.atomic_write ~mode:0o600 (state_path runtime r.id) payload

let read_state runtime id =
  match State_store.read_json (state_path runtime id) with
  | Ok (`Assoc f) ->
      let s = Json_util.string_default "status" (`Assoc f) "expired" in
      let expires = match List.assoc_opt "expires_at" f with Some (`Float x) -> x | Some (`Int x) -> float_of_int x | _ -> 0.0 in
      Ok
        {
          Approval.id = Json_util.string_default "id" (`Assoc f) id;
          nonce = None;
          nonce_sha256 = Json_util.string_default "nonce_sha256" (`Assoc f) "";
          action = Json_util.string_default "action" (`Assoc f) "";
          detail = Json_util.string_default "detail" (`Assoc f) "";
          agent = Json_util.string_default "agent" (`Assoc f) "agent";
          session = Json_util.string_opt "session" (`Assoc f);
          created_at = Json_util.string_default "created_at" (`Assoc f) "";
          expires_at = expires;
          expires_at_iso = Json_util.string_default "expires_at_iso" (`Assoc f) "";
          status = Approval.status_of_string s;
          answered_at = Json_util.string_opt "answered_at" (`Assoc f);
          answered_by = Json_util.string_opt "answered_by" (`Assoc f);
        }
  | Ok _ -> Error "approval state is not an object"
  | Error e -> Error e

let list_files runtime =
  let d = state_dir runtime in
  if not (Sys.file_exists d && Sys.is_directory d) then []
  else Sys.readdir d |> Array.to_list |> List.filter (fun n -> Filename.check_suffix n ".json") |> List.sort String.compare
