(** DSH native session log adapter (SPEC §3.1.2, §7 §3). Native store:
    [$DSH_HOME/sessions/<cwd-slug>/<session-id>/session.v4.jsonl.zstd] — a
    zstd container of many small frames, each one JSONL row. The first line
    is the session header [{type:session, version:4, id, createdAt, cwd,
    parentSession?, origin?, delegationDepth?, …}]; event lines are
    [{type, seq, time (ms), data}]: [turn/start]/[turn/end],
    [user/message], [assistant/message], [model/selection],
    [request/header], [session/title], … Only header version 4 is read
    (format gated, R16). *)

module S = Harness_sig

let engine = S.Dsh
let format_version = "dsh-v4"

let roots (env : S.env) = S.roots_for S.Dsh env

let is_session_file name = name = "session.v4.jsonl.zstd"

let list (env : S.env) ~since ~max_files =
  let dirs = List.map (fun r -> Filename.concat r "sessions") (roots env) in
  S.list_sources S.Dsh ~roots:dirs ~since ~max_files ~depth:2 ~accept:is_session_file ()

(** Decompress a multi-frame zstd file in-process (bytesrw / libzstd). If the
    stream is damaged (a torn tail frame), the rows decoded before the damage
    are returned; the JSONL reader skips any partial last line. *)
let decompress (path : string) : string S.result =
  match (try Ok (open_in_bin path) with Sys_error m -> Error m) with
  | Error m -> Error (S.Unreadable m)
  | Ok ic ->
      let st = try Some (Unix.fstat (Unix.descr_of_in_channel ic)) with Unix.Unix_error _ -> None in
      let too_large =
        match st with Some st -> st.Unix.st_size > S.max_record_bytes | None -> false
      in
      Fun.protect
        ~finally:(fun () -> close_in_noerr ic)
        (fun () ->
          if too_large then Error S.Too_large
          else
            let buf = Buffer.create 65536 in
            let push slice =
              let s = Bytesrw.Bytes.Slice.bytes slice in
              let first = Bytesrw.Bytes.Slice.first slice in
              let len = Bytesrw.Bytes.Slice.length slice in
              Buffer.add_subbytes buf s first len;
              if Buffer.length buf > S.max_record_bytes then
                raise Exit
            in
            let damaged = ref None in
            (try
               let reader = Bytesrw.Bytes.Reader.of_in_channel ic in
               let z = Bytesrw_zstd.decompress_reads () reader in
               let rec loop () =
                 match Bytesrw.Bytes.Reader.read z with
                 | slice when Bytesrw.Bytes.Slice.is_eod slice -> ()
                 | slice ->
                     push slice;
                     loop ()
               in
               loop ()
             with
             | Bytesrw.Bytes.Stream.Error e -> damaged := Some (Bytesrw.Bytes.Stream.error_message e)
             | Exit -> damaged := Some "record too large");
            match !damaged with
            | Some m when Buffer.length buf = 0 -> Error (S.Decode_failed m)
            | _ -> Ok (Buffer.contents buf))

(** A JSON integer in milliseconds → ISO 8601 UTC string. *)
let iso_of_ms (ms : int64 option) : string option =
  match ms with
  | None -> None
  | Some ms -> (
      match Ptime.of_float_s (Int64.to_float ms /. 1000.) with
      | None -> None
      | Some t -> Ptime.to_rfc3339 ~frac_s:3 t |> fun s -> Some s)

let ms_of_json (j : Yojson.Safe.t) (k : string) : int64 option = Json.int64_opt k j

let header_of_json (j : Yojson.Safe.t) : (S.header, S.read_error) result =
  if Json.string_opt "type" j <> Some "session" then Error (S.Format_changed "first line is not a session header")
  else
    match Json.int_opt "version" j with
    | Some 4 -> (
        match Json.string_opt "id" j with
        | Some id when id <> "" ->
            let origin_hint =
              match Json.string_opt "origin" j with
              | Some "subagent" | Some "side" | Some "rewind" -> Some S.Subagent
              | _ -> (
                  match ms_of_json j "delegationDepth" with
                  | Some d when d > 0L -> Some S.Subagent
                  | _ -> None)
            in
            Ok
              {
                S.thread_id = id;
                parent_thread_id = (match Json.string_opt "parentSession" j with Some s when s <> "" -> Some s | _ -> None);
                cwd = Json.string_opt "cwd" j;
                started_at = iso_of_ms (ms_of_json j "createdAt");
                origin_hint;
                title = None;
                excluded = None;
              }
        | _ -> Error (S.Format_changed "session header has no id"))
    | Some v -> Error (S.Format_changed (Printf.sprintf "unsupported session version %d" v))
    | None -> Error (S.Format_changed "session header has no version")

let first_json (path : string) : (Yojson.Safe.t, S.read_error) result =
  match decompress path with
  | Error e -> Error e
  | Ok text -> (
      let rec find = function
        | Seq.Nil -> Error (S.Format_changed "empty session log")
        | Seq.Cons (j, rest) -> (
            match Json.string_opt "type" j with
            | Some "session" -> Ok j
            | _ -> find (rest ()))
      in
      (* the header is the first valid JSON line *)
      let lines = S.jsonl_of_string text in
      find (lines ()))

let header (src : S.source) : S.header option S.result =
  match first_json src.path with
  | Error e -> Error e
  | Ok j -> ( match header_of_json j with Ok h -> Ok (Some h) | Error e -> Error e)

let text_of content =
  match content with
  | `List blocks ->
      blocks
      |> List.filter_map (fun b ->
             match Json.string_opt "type" b with
             | Some "text" -> Json.string_opt "text" b
             | _ -> None)
      |> String.concat "\n\n"
  | `String s -> s
  | _ -> ""

let events (src : S.source) : S.event Seq.t S.result =
  match decompress src.path with
  | Error e -> Error e
  | Ok text ->
      let out = ref [] in
      let emit e = out := e :: !out in
      let header_seen = ref false in
      let cur_model = ref None in
      let cur_provider = ref None in
      let err = ref None in
      Seq.iter
        (fun j ->
          if !err = None then
            let typ = Json.string_opt "type" j in
            let data = match Json.member_opt "data" j with Some d -> d | None -> `Null in
            let at = iso_of_ms (ms_of_json j "time") in
            if not !header_seen then (
              match header_of_json j with
              | Ok h ->
                  header_seen := true;
                  emit (S.Header h)
              | Error e -> err := Some e)
            else
              match typ with
              | Some "turn/start" -> emit (S.Turn_start { at })
              | Some "turn/end" ->
                  let reason = match Json.member_opt "reason" data with Some r -> r | None -> `Null in
                  let final =
                    if Json.string_opt "kind" reason = Some "completed" then Json.string_opt "final" data else None
                  in
                  emit (S.Turn_end { at; final })
              | Some "user/message" -> (
                  let source = match Json.member_opt "source" data with Some s -> s | None -> `Null in
                  let kind = Json.string_opt "kind" source in
                  match kind with
                  | Some "user" ->
                      let t = text_of (Option.value (Json.member_opt "content" data) ~default:`Null) in
                      if t <> "" then emit (S.User { at; text = t; injected = false })
                  | Some "agent-message" ->
                      let t = text_of (Option.value (Json.member_opt "content" data) ~default:`Null) in
                      if t <> "" then emit (S.User { at; text = t; injected = true })
                  | _ -> ())
              | Some "assistant/message" -> (
                  let msg = match Json.member_opt "message" data with Some m -> m | None -> `Null in
                  let source = match Json.member_opt "source" msg with Some s -> s | None -> `Null in
                  let model = Json.string_opt "model" source in
                  let provider = Json.string_opt "provider" source in
                  if model <> None then cur_model := model;
                  if provider <> None then cur_provider := provider;
                  let t = text_of (Option.value (Json.member_opt "content" msg) ~default:`Null) in
                  if t <> "" then
                    emit
                      (S.Assistant
                         {
                           at;
                           text = t;
                           model = (match model with Some _ -> model | None -> !cur_model);
                           provider = (match provider with Some _ -> provider | None -> !cur_provider);
                           message_id = Json.string_opt "id" data;
                         }))
              | Some "model/selection" ->
                  let model = Json.string_opt "model" data in
                  let provider = Json.string_opt "provider" data in
                  cur_model := model;
                  cur_provider := provider;
                  emit (S.Model { model; provider })
              | Some "request/header" -> (
                  let header = match Json.member_opt "header" data with Some h -> h | None -> `Null in
                  let config = match Json.member_opt "config" header with Some c -> c | None -> `Null in
                  let model = Json.string_opt "model" config in
                  let provider = Json.string_opt "provider" config in
                  if model <> None then cur_model := model;
                  if provider <> None then cur_provider := provider;
                  match model, provider with
                  | None, None -> ()
                  | _ -> emit (S.Model { model; provider }))
              | Some "session/title" -> (
                  match
                    match Json.string_opt "title" data with
                    | Some t -> Some t
                    | None -> (
                        match Json.member_opt "data" data with
                        | Some inner -> Json.string_opt "title" inner
                        | None -> None)
                  with
                  | Some t -> emit (S.Title t)
                  | None -> ())
              | _ -> ())
        (S.jsonl_of_string text);
      (match !err with
      | Some e -> Error e
      | None -> if not !header_seen then Error (S.Format_changed "no session header") else Ok (List.to_seq (List.rev !out)))
