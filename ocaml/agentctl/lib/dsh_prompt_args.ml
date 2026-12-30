(** Pure DSH prompt argument and fallback contracts. *)

let reserved_positionals = [ "prompt"; "session"; "init"; "start"; "stop" ]
let cell_id_re = Str.regexp "c-[0-9a-f]+"
let looks_like_cell_id s = Str.string_match (Str.regexp "^c-[0-9a-f]+$") s 0
let is_reserved s = List.mem s reserved_positionals || looks_like_cell_id s
let fallback_text ~text ~sub2 ~sub =
  match text with
  | Some t when t <> "" -> Some t
  | _ ->
      let candidates = List.filter_map (fun x -> x) [ sub2; sub ] in
      List.find_opt (fun s -> not (is_reserved s)) candidates
let resolve_text ~text ~sub2 ~sub = match fallback_text ~text ~sub2 ~sub with Some t when String.trim t <> "" -> Some t | _ -> None
let default_mode mode = match mode with Some m when m <> "" -> m | _ -> "queue"
let missing_error = Json_util.error "prompt_missing" "cell dsh prompt needs --text <prompt>"
let prompt_failed message = Json_util.error "dsh_prompt_failed" message
let session_failed message = Json_util.error "dsh_session_failed" message
let valid_mode = function "queue" | "steer" -> true | _ -> false
let prompt_requires_text = true
