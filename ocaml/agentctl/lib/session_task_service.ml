(** P2 session task lifecycle service. *)

let runtime root = Filename.concat root "runtime"

let run ~root ~sid =
  match State_store.read_session (runtime root) sid with
  | Error e -> Error e
  | Ok (_, _) -> (
      match Session_start_service.run ~root ~sid with
      | j when not (Json_util.bool_default "ok" j false) -> Error (Yojson.Safe.to_string j)
      | _ -> Ok (`Assoc [ ("ok", `Bool true); ("session", `String sid); ("status", `String "running") ]))

let should_exit ~status = Task_exec.task_should_exit ~status

let watch ~root ~sid ~interval ~max_ticks =
  let stop = ref false in
  let handler _ = stop := true in
  Sys.set_signal Sys.sigterm (Sys.Signal_handle handler);
  Sys.set_signal Sys.sigint (Sys.Signal_handle handler);
  let rec loop n =
    if !stop || n >= max_ticks then `Assoc [ ("ok", `Bool true); ("session", `String sid); ("status", `String (if !stop then "stopped" else "running")) ]
    else
      match State_store.read_session (runtime root) sid with
      | Error _ -> `Assoc [ ("ok", `Bool true); ("session", `String sid); ("status", `String "gone") ]
      | Ok (_, data) ->
          let status = Json_util.string_default "status" data "" in
          if should_exit ~status then `Assoc [ ("ok", `Bool true); ("session", `String sid); ("status", `String status) ]
          else (Unix.sleepf interval; loop (n + 1))
  in
  loop 0
