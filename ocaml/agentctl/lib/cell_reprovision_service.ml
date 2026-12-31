(** P2 cell reprovision service. *)

let run ~root ~cell_id =
  match State_store.read_cell root cell_id with
  | Error e -> Error e
  | Ok cell -> (
      match Dsh_profile_service.init ~root ~cell_id ~cell () with
      | j when not (Json_util.bool_default "ok" j false) -> Error (Yojson.Safe.to_string j)
      | j ->
          ignore (Audit_store.append_cell root cell_id ~action:Cell_snapshot_clone_contract.reprovision_action ~detail:Cell_snapshot_clone_contract.reprovision_audit);
          Ok (j, Cell_snapshot_clone_contract.reprovision_response ~cell_id))
