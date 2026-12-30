(** P2 approval UI loop: expire stale requests and resolve pending decisions. *)

let tick ~root ~now =
  Approval_server_service.expire_stale ~root ~now;
  let pending = Approval_server_service.list_pending ~root ~now in
  `Assoc [ ("ok", `Bool true); ("pending", `List (List.map (fun (r : Approval.request) -> Approval.to_json r) pending)) ]

let run ~root ~duration ~display ~use_gui =
  let deadline = Unix.gettimeofday () +. duration in
  let shown = Hashtbl.create 16 in
  let rec loop () =
    let now = Unix.gettimeofday () in
    ignore (tick ~root ~now);
    if use_gui then
      List.iter (fun (r : Approval.request) ->
          if r.status = Approval.Pending && r.nonce <> Some "" && not (Hashtbl.mem shown r.id) then (
            Hashtbl.add shown r.id true;
            match r.nonce with
            | Some nonce -> (
                match Approval_gui_service.show ~display ~agent:r.agent ~session:r.session ~action:r.action ~detail:r.detail ~nonce ~timeout:(Approval_timeout_service.timeout_for ~expires_at:r.expires_at ~now) with
                | Some yes -> ignore (Approval_server_service.handle ~root ~now:(Unix.gettimeofday ()) ~op:"answer" (`Assoc [ ("nonce", `String nonce); ("yes", `Bool yes) ]))
                | None -> ())
            | None -> ()))
        (Approval_server_service.list_pending ~root ~now);
    if Unix.gettimeofday () < deadline then (Unix.sleepf 0.2; loop ())
  in
  loop ()
