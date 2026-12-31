(** P2 bridge heartbeat gap auditing. *)

let audit_gap ~root ~cell_id ~since ~gap_timeout =
  ignore (Audit_store.append_cell root cell_id ~action:"cell.report_gap" ~detail:(`Assoc [ ("since", `Float since); ("gap_timeout", `Float gap_timeout) ]));
  `Assoc [ ("cell", `String cell_id); ("audited", `Bool true) ]

let should_flag ~now ~last_hb ~gap_timeout = gap_timeout > 0.0 && last_hb > 0.0 && now -. last_hb > gap_timeout
