(** P2 real cell evidence collection. *)

let run ~root ~cell_id =
  let ts = Evidence_collect_contract.timestamp_of_time (Unix.localtime (Unix.time ())) in
  let report_id = Evidence_collect_contract.report_id_now () in
  match Evidence_collect_contract.collect_for_cell ~root ~cell_id ~report_id ~ts with
  | Error e -> Json_util.error "no_such_cell" e
  | Ok (_, path, artifacts) ->
      Evidence_collect_contract.response ~cell_id ~report_id ~report:path ~artifacts:(List.length artifacts)
