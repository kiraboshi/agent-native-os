(** pi session adapter (SPEC §3.1.2). Native store:
    [$PI_HOME/agent/sessions/<cwd-slug>/<ts>_<uuid>.jsonl] (one level of
    cwd-slug directories). JSONL: header [{type:session, version, id, cwd,
    timestamp}], [model_change] (modelId/model, provider), [message] with
    [message.role] user/assistant/toolResult/system, content blocks
    text/toolCall/thinking. Each user message opens a turn; assistant text
    blocks form the response. *)

module S = Harness_sig

let engine = S.Pi
let format_version = "pi-v1"
let roots (env : S.env) = S.roots_for S.Pi env

let is_jsonl name = Filename.check_suffix name ".jsonl"

let list (env : S.env) ~since ~max_files =
  let dirs = List.map (fun r -> Filename.concat r "agent/sessions") (roots env) in
  S.list_sources S.Pi ~roots:dirs ~since ~max_files ~depth:1 ~accept:is_jsonl ()

let text_of content kinds =
  match content with
  | `String s -> s
  | `List blocks ->
      blocks
      |> List.filter_map (fun b ->
             match Json.string_opt "type" b with
             | Some t when List.mem t kinds -> Json.string_opt "text" b
             | _ -> None)
      |> String.concat "\n\n"
  | _ -> ""

let header_of_entry (j : Yojson.Safe.t) : S.header option =
  if Json.string_opt "type" j <> Some "session" then None
  else
    match Json.string_opt "id" j with
    | Some id when id <> "" ->
        Some
          {
            S.thread_id = id;
            parent_thread_id = None;
            cwd = Json.string_opt "cwd" j;
            started_at = Json.string_opt "timestamp" j;
            origin_hint = None;
            title = None;
            excluded = None;
          }
    | _ -> None

let header (src : S.source) : S.header option S.result =
  match S.read_file_capped src.path with
  | Error e -> Error e
  | Ok text ->
      let rec find = function
        | Seq.Nil -> None
        | Seq.Cons (j, rest) -> (
            match header_of_entry j with Some h -> Some h | None -> find (rest ()))
      in
      Ok (find (S.jsonl_of_string text ()))

let events (src : S.source) : S.event Seq.t S.result =
  match S.read_file_capped src.path with
  | Error e -> Error e
  | Ok text ->
      let out = ref [] in
      let emit e = out := e :: !out in
      let model = ref None in
      let provider = ref None in
      let seen_header = ref false in
      let current = ref false in
      let opened = ref false in
      Seq.iter
        (fun j ->
          let typ = Json.string_opt "type" j in
          if typ = Some "title" || typ = Some "title_change" then (
            match Json.string_opt "title" j with
            | Some t when String.trim t <> "" -> emit (S.Title (String.trim t))
            | _ -> ())
          else if not !seen_header then (
            match header_of_entry j with
            | Some h ->
                seen_header := true;
                opened := true;
                emit (S.Header h)
            | None -> ())
          else
            let at = Json.string_opt "timestamp" j in
            match typ with
            | Some "model_change" ->
                let m = match Json.string_opt "modelId" j with Some m -> Some m | None -> Json.string_opt "model" j in
                if m <> None then model := m;
                (match Json.string_opt "provider" j with Some p -> provider := Some p | None -> ());
                emit (S.Model { model = !model; provider = !provider })
            | Some "session_info" -> (
                match Json.string_opt "name" j with
                | Some t when String.trim t <> "" -> emit (S.Title (String.trim t))
                | _ -> ())
            | Some "message" -> (
                let msg = match Json.member_opt "message" j with Some m -> m | None -> `Null in
                match Json.string_opt "role" msg with
                | Some "user" ->
                    let t = text_of (Option.value (Json.member_opt "content" msg) ~default:`Null) [ "text" ] in
                    if t <> "" then (
                      emit (S.User { at; text = t; injected = false });
                      current := true)
                | Some "assistant" when !current ->
                    let t = text_of (Option.value (Json.member_opt "content" msg) ~default:`Null) [ "text" ] in
                    if t <> "" then
                      emit
                        (S.Assistant
                           {
                             at;
                             text = t;
                             model = (match Json.string_opt "model" msg with Some m when m <> "" -> Some m | _ -> !model);
                             provider = (match Json.string_opt "provider" msg with Some p when p <> "" -> Some p | _ -> !provider);
                             message_id = None;
                           })
                | _ -> ())
            | _ -> ())
        (S.jsonl_of_string text);
      if not !opened then Ok Seq.empty else Ok (List.to_seq (List.rev !out))
