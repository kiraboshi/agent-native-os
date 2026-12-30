(** P2 approval broker state persistence and Unix-socket protocol server. *)

let state_dir root = Approval_store.state_dir (Filename.concat root "runtime")
let socket_path root = Approval_store.socket_path (Filename.concat root "runtime")

let list_pending ~root ~now =
  let d = state_dir root in
  if not (Sys.file_exists d && Sys.is_directory d) then []
  else
    Sys.readdir d |> Array.to_list |> List.sort String.compare
    |> List.filter_map (fun n ->
           if not (Filename.check_suffix n ".json") then None
           else
             let id = Filename.chop_suffix n ".json" in
             match Approval_store.read_state (Filename.concat root "runtime") id with
             | Ok r when r.status = Approval.Pending && r.expires_at > now -> Some r
             | _ -> None)

let expire_stale ~root ~now =
  let d = state_dir root in
  if Sys.file_exists d && Sys.is_directory d then
    Sys.readdir d |> Array.to_list |> List.iter (fun n ->
        if Filename.check_suffix n ".json" then
          let id = Filename.chop_suffix n ".json" in
          match Approval_store.read_state (Filename.concat root "runtime") id with
          | Ok r when r.status = Approval.Pending && r.expires_at <= now ->
              Approval_store.write_state (Filename.concat root "runtime") (Approval.expire r ~now:(string_of_float now))
          | _ -> ())

let handle ~root ~now ~op msg =
  match op with
  | "list" -> `Assoc [ ("ok", `Bool true); ("pending", `List (List.map (fun r -> Approval.to_json { r with nonce = None }) (list_pending ~root ~now))) ]
  | "request" ->
      let action = Json_util.string_default "action" msg "" in
      let detail = Json_util.string_default "detail" msg "" in
      let agent = Json_util.string_default "agent" msg "agent" in
      let session = Json_util.string_opt "session" msg in
      let ttl = Approval_ui_contract.request_ttl (Json_util.int_default "ttl" msg 600) in
      if String.trim action = "" || String.trim detail = "" then Approval.protocol_error "action and detail are required"
      else
        let id = "ap-" ^ String.sub (Digest.to_hex (Digest.string (Printf.sprintf "%f:%s:%s" now action detail))) 0 16 in
        let nonce = Digest.to_hex (Digest.string (id ^ string_of_float now ^ action)) in
        let expires_at = now +. float_of_int ttl in
        (match Approval.make ~id ~nonce ~action ~detail ~agent ~session ~created_at:(Json_util.now_iso ()) ~expires_at ~expires_at_iso:(string_of_float expires_at) with
        | Error e -> Approval.protocol_error e
        | Ok r -> Approval_store.write_state (Filename.concat root "runtime") r; Approval.request_response ~id:r.id ~status:r.status ~action:r.action ~detail:r.detail)
  | "answer" ->
      let nonce = Json_util.string_default "nonce" msg "" in
      let yes = Json_util.bool_default "yes" msg false in
      let rec find = function
        | [] -> Approval.protocol_error "invalid or already-used nonce"
        | (r : Approval.request) :: rs ->
            if r.status = Approval.Pending && r.nonce = Some nonce then
              (match Approval.resolve r ~nonce ~decision:(if yes then "approved" else "denied") ~answerer:"uid" ~now ~now_iso:(Json_util.now_iso ()) with
              | Error e -> Approval.protocol_error e
              | Ok r' -> Approval_store.write_state (Filename.concat root "runtime") r'; Approval.resolve_response ~id:r'.id ~status:(Approval.status_to_string r'.status))
            else find rs
      in
      find (list_pending ~root ~now)
  | _ -> Approval.protocol_error "unknown approval operation"
