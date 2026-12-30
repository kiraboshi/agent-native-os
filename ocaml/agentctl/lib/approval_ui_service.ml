(** P2 approval UI loop: expire stale requests and resolve pending decisions. *)

let tick ~root ~now =
  Approval_server_service.expire_stale ~root ~now;
  let pending = Approval_server_service.list_pending ~root ~now in
  `Assoc [ ("ok", `Bool true); ("pending", `List (List.map (fun (r : Approval.request) -> Approval.to_json r) pending)) ]

let run ~root ~duration =
  let deadline = Unix.gettimeofday () +. duration in
  let rec loop () =
    ignore (tick ~root ~now:(Unix.gettimeofday ()));
    if Unix.gettimeofday () < deadline then (Unix.sleepf 0.2; loop ())
  in
  loop ()
