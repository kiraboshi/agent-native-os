(** P2 approve ui command: display safety, server loop and GUI loop. *)

let agent_displays ~root =
  let runtime = Filename.concat root "runtime" in
  match State_store.all_sessions runtime with
  | [] -> []
  | xs -> List.filter_map (fun (_, d) -> match Json_util.member "display" d with Some (`Int i) -> Some (":" ^ string_of_int i) | _ -> None) xs

let run ~root ~display ~no_gui ~timeout =
  let displays = agent_displays ~root in
  match Approval_peer_service.check_display ~display ~session_displays:displays with
  | Error e -> Json_util.error "approval_display_refused" e
  | Ok () ->
      Approval_socket_service.serve ~root ~timeout;
      Json_util.with_ok true (`Assoc [ ("display", `String display); ("gui", `Bool (not no_gui)); ("timeout", `Float timeout) ])
