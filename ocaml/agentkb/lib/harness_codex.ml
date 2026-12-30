(** Codex rollout adapter (SPEC §3.1.2). Native store:
    [$CODEX_HOME/sessions/YYYY/MM/DD/rollout-<ts>-<uuid>.jsonl]. Each line is
    [{timestamp, type, payload}]: [session_meta] names the thread and cwd,
    [turn_context] carries the model, [event_msg] [task_started] /
    [task_complete] bracket turns (with the final report), [response_item]
    [message] carries user/assistant text. *)

module S = Harness_sig

let engine = S.Codex
let format_version = "codex-v1"

let roots (env : S.env) = S.roots_for S.Codex env

let is_rollout_name name =
  let n = String.length name in
  n > 13 && String.sub name 0 8 = "rollout-" && Filename.check_suffix name ".jsonl"

let list (env : S.env) ~since ~max_files =
  let roots = roots env in
  List.fold_left
    (fun acc root ->
      let remaining = max_files - List.length acc in
      if remaining <= 0 then acc
      else
        let sessions = Filename.concat root "sessions" in
        acc
        @ S.list_sources S.Codex ~roots:[ sessions ] ~since ~max_files:remaining ~depth:3
            ~accept:is_rollout_name ())
    [] roots

let synthetic_user_prefixes =
  [
    "# AGENTS.md instructions for ";
    "<environment_context>";
    "<permissions instructions>";
    "<user_instructions>";
    "<turn_aborted>";
  ]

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

let session_meta (j : Yojson.Safe.t) : S.header option =
  let p = match Json.member_opt "payload" j with Some p -> p | None -> `Null in
  match
    match Json.string_opt "id" p with
    | Some id when id <> "" -> Some id
    | _ -> (
        match Json.string_opt "session_id" p with Some id when id <> "" -> Some id | _ -> None)
  with
  | None -> None
  | Some id ->
      let cwd = Json.string_opt "cwd" p in
      let parent = match Json.string_opt "parent_thread_id" p with Some s when s <> "" -> Some s | _ -> None in
      let excluded =
        match Json.string_opt "thread_source" p with
        | Some "guardian_review" -> Some "guardian-review"
        | _ -> None
      in
      let origin_hint =
        match Json.member_opt "source" p with
        | Some (`Assoc _ as src) -> (
            match Json.member_opt "subagent" src with Some _ -> Some S.Subagent | None -> None)
        | Some (`String "subagent") -> Some S.Subagent
        | _ -> None
      in
      let started_at = match Json.string_opt "timestamp" p with Some s -> Some s | None -> Json.string_opt "timestamp" j in
      Some
        {
          S.thread_id = id;
          parent_thread_id = parent;
          cwd;
          started_at;
          origin_hint;
          title = None;
          excluded;
        }

(* The rollout's own file name ends with the child's uuid; a child session
   carries its parent's id in session_meta. When they differ, the file's id is
   the child's thread and the meta id its parent. *)
let file_uuid (path : string) : string option =
  let base = Filename.basename path in
  let n = String.length base in
  if n < 6 then None
  else
    let stem = String.sub base 0 (n - 6) in
    let len = String.length stem in
    if len >= 36 then Some (String.sub stem (len - 36) 36) else None

let adjust_child (path : string) (h : S.header) : S.header =
  match file_uuid path with
  | Some fid when fid <> h.S.thread_id ->
      { h with thread_id = fid; parent_thread_id = Some h.thread_id }
  | _ -> h

let header (src : S.source) : S.header option S.result =
  match S.read_file_capped src.path with
  | Error e -> Error e
  | Ok text ->
      let meta = ref None in
      Seq.iter
        (fun j ->
          if !meta = None && Json.string_opt "type" j = Some "session_meta" then
            match session_meta j with Some h -> meta := Some h | None -> ())
        (S.jsonl_of_string text);
      Ok (Option.map (adjust_child src.path) !meta)

let events (src : S.source) : S.event Seq.t S.result =
  match S.read_file_capped src.path with
  | Error e -> Error e
  | Ok text ->
      let lines = S.jsonl_of_string text in
      let cur = ref None in
      let saw_task = ref false in
      let hdr = ref None in
      let model = ref None in
      let out = ref [] in
      let emit e = out := e :: !out in
      let open_ at =
        cur := Some (Option.value at ~default:"");
        emit (S.Turn_start { at })
      in
      Seq.iter
        (fun j ->
          let typ = Json.string_opt "type" j in
          let payload = match Json.member_opt "payload" j with Some p -> p | None -> `Null in
          let at = Json.string_opt "timestamp" j in
          match typ with
          | Some "session_meta" -> (
              match !hdr with
              | Some _ -> ()
              | None -> (
                  match session_meta j with
                  | None -> ()
                  | Some h ->
                      let h = adjust_child src.path h in
                      hdr := Some h;
                      emit (S.Header h)))
          | Some "turn_context" -> (
              match Json.string_opt "model" payload with
              | Some m ->
                  model := Some m;
                  emit (S.Model { model = Some m; provider = None })
              | None -> ())
          | Some "event_msg" -> (
              match Json.string_opt "type" payload with
              | Some "task_started" ->
                  saw_task := true;
                  open_ at
              | Some "task_complete" -> (
                  let final = Json.string_opt "last_agent_message" payload in
                  emit (S.Turn_end { at; final });
                  cur := None)
              | _ -> ())
          | Some "response_item" -> (
              if Json.string_opt "type" payload = Some "message" then
                match Json.string_opt "role" payload with
                | Some "user" ->
                    (* after a completed task a new user message starts the next
                       turn (rollouts without task events open one per user message) *)
                    if !cur = None && !saw_task then cur := Some (Option.value at ~default:"");
                    let t = text_of (Option.value (Json.member_opt "content" payload) ~default:`Null) [ "input_text" ] in
                    if
                      t <> ""
                      && not (List.exists (fun p -> String.length t >= String.length p && String.sub t 0 (String.length p) = p) synthetic_user_prefixes)
                    then (
                      (* rollouts without task events: a user message opens a turn *)
                      (match !cur with None -> open_ at | Some _ -> ());
                      emit (S.User { at; text = t; injected = false }))
                | Some "assistant" ->
                    let t = text_of (Option.value (Json.member_opt "content" payload) ~default:`Null) [ "output_text" ] in
                    if t <> "" && !cur <> None then
                      emit (S.Assistant { at; text = t; model = !model; provider = None; message_id = None })
                | _ -> ())
          | _ -> ())
        lines;
      Ok (List.to_seq (List.rev !out))
