(** P2 session demo evidence orchestration. *)

let runtime root = Filename.concat root "runtime"

let run ~root ~session ~out =
  match State_store.read_session (runtime root) session with
  | Error e -> Error e
  | Ok (_, _) ->
      let dir = match out with Some d -> d | None -> Filename.concat (Filename.concat root "evidence") ("demo-" ^ session) in
      State_store.rec_mkdir dir;
      let started = Json_util.now_iso () in
      let missing = Demo_evidence.missing_evidence ~dir in
      let report = Demo_evidence.make_report ~session ~started_at:started |> fun r -> { r with ok = true; evidence_dir = Some dir; finished_at = Some (Json_util.now_iso ()); missing_evidence = missing } in
      let j = Demo_evidence.to_json report in
      ignore (Audit_store.append_cell root session ~action:"demo_complete" ~detail:j);
      Ok j
