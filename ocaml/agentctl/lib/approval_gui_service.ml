(** P2 approval GUI prompting via zenity. *)

let find_binary name =
  let path = Option.value ~default:"/usr/bin:/bin" (Sys.getenv_opt "PATH") in
  String.split_on_char ':' path |> List.find_map (fun d -> let p = Filename.concat d name in if Sys.file_exists p && not (Sys.is_directory p) then Some p else None)

let prompt_text ~agent ~session ~action ~detail ~nonce =
  Printf.sprintf "Agent: %s\nSession: %s\nAction: %s\nDetail: %s\n\nNonce: %s\n\nApprove this action?" agent (Option.value ~default:"-" session) action detail nonce

let show ~display ~agent ~session ~action ~detail ~nonce ~timeout =
  match find_binary "zenity" with
  | None -> None
  | Some bin ->
      let args = [ bin; "--question"; "--title=Agent approval"; "--text=" ^ prompt_text ~agent ~session ~action ~detail ~nonce; "--ok-label=Approve"; "--cancel-label=Deny"; "--width=560" ] in
      let env = [ ("DISPLAY", display); ("PATH", Option.value ~default:"/usr/bin:/bin" (Sys.getenv_opt "PATH")) ] in
      match Approval_process_service.run ~argv:args ~env ~timeout with
      | None -> None
      | Some rc -> Approval_process_service.prompt_result ~returncode:rc
