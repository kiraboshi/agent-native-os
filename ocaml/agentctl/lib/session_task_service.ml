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
