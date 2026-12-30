(** Reference and handle grammar. Pure; see the .mli. *)

type scheme = Agentos | Decodex | Arboretum

type kind =
  | Plan
  | Decision
  | Evaluation
  | Doc
  | Method
  | Card
  | Work
  | Attempt
  | Run
  | Exception
  | Pr

type content_address = string

type knowledge = {
  scheme : scheme;
  knowledge_base : string;
  remote : string option;
  path : string;
  anchor : string option;
  content : content_address option;
}

type memory_turn = {
  base : string;
  thread_id : string;
  turn : int;
  content : content_address option;
}

type thread_ref = {
  thread_id : string;
  turn : int option;
  content : content_address option;
}

type req_kind = Fr | Inv
type requirement = { req_kind : req_kind; req_id : string }

type t =
  | Handle of kind * string * string option * string option * content_address option
  | Requirement of requirement
  | Ref of knowledge
  | Memory_turn of memory_turn
  | Thread of thread_ref

let string_of_kind = function
  | Plan -> "plan"
  | Decision -> "decision"
  | Evaluation -> "evaluation"
  | Doc -> "doc"
  | Method -> "method"
  | Card -> "card"
  | Work -> "work"
  | Attempt -> "attempt"
  | Run -> "run"
  | Exception -> "exception"
  | Pr -> "pr"

let kind_of_string = function
  | "plan" -> Some Plan
  | "decision" -> Some Decision
  | "evaluation" -> Some Evaluation
  | "doc" -> Some Doc
  | "method" -> Some Method
  | "card" -> Some Card
  | "work" -> Some Work
  | "attempt" -> Some Attempt
  | "run" -> Some Run
  | "exception" -> Some Exception
  | "pr" -> Some Pr
  | _ -> None

let string_of_scheme = function
  | Agentos -> "agentos"
  | Decodex -> "decodex"
  | Arboretum -> "arboretum"

let bad message = Err.make Err.Bad_ref message

(* ------------------------------------------------------------------ *)
(* Character classes *)

let is_hex_lower c = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')
let is_digit c = c >= '0' && c <= '9'
let is_lower c = c >= 'a' && c <= 'z'
let is_upper c = c >= 'A' && c <= 'Z'
let is_alpha c = is_lower c || is_upper c
let is_alnum c = is_alpha c || is_digit c

let is_thread_id s =
  String.length s >= 1 && String.length s <= 200
  && String.for_all (fun c -> is_alnum c || c = '_' || c = '.' || c = '-') s

let all_digits s = s <> "" && String.for_all is_digit s

let is_content_address s =
  String.length s = 7 + 64
  && String.sub s 0 7 = "sha256:"
  && String.for_all is_hex_lower (String.sub s 7 64)

let address_of_hash hex =
  if String.length hex = 64 && String.for_all is_hex_lower hex then
    Some ("sha256:" ^ hex)
  else None

let parse_content_address s =
  if is_content_address s then Ok s
  else Error (bad ("content address must be sha256:<64 lowercase hex>: " ^ s))

(* ------------------------------------------------------------------ *)
(* Percent encoding *)

let encode_segment s =
  let buf = Buffer.create (String.length s) in
  String.iter
    (fun c ->
      if
        is_alnum c || c = '-' || c = '.' || c = '_' || c = '~'
      then Buffer.add_char buf c
      else Buffer.add_string buf (Printf.sprintf "%%%02X" (Char.code c)))
    s;
  Buffer.contents buf

let hex_value c =
  if is_digit c then Some (Char.code c - Char.code '0')
  else if c >= 'a' && c <= 'f' then Some (Char.code c - Char.code 'a' + 10)
  else if c >= 'A' && c <= 'F' then Some (Char.code c - Char.code 'A' + 10)
  else None

let decode_segment s =
  let n = String.length s in
  let buf = Buffer.create n in
  let rec loop i =
    if i < n then
      if s.[i] = '%' && i + 2 < n then
        match (hex_value s.[i + 1], hex_value s.[i + 2]) with
        | Some hi, Some lo ->
            Buffer.add_char buf (Char.chr ((hi * 16) + lo));
            loop (i + 3)
        | _ ->
            Buffer.add_char buf s.[i];
            loop (i + 1)
      else (
        Buffer.add_char buf s.[i];
        loop (i + 1))
  in
  loop 0;
  Buffer.contents buf

(* ------------------------------------------------------------------ *)
(* Content pins *)

let split_content_pin s =
  let n = String.length s in
  let rec find i =
    if i + 8 + 64 > n then None
    else if
      String.sub s i 8 = "~sha256:"
      && (let ok = ref true in
          for j = i + 8 to i + 8 + 63 do
            if not (is_hex_lower s.[j]) then ok := false
          done;
          !ok)
      && (i + 8 + 64 = n || s.[i + 8 + 64] = '#')
    then Some i
    else find (i + 1)
  in
  match find 0 with
  | None -> (s, None)
  | Some i ->
      let pin = "sha256:" ^ String.sub s (i + 8) 64 in
      let rest =
        String.sub s 0 i ^ String.sub s (i + 8 + 64) (n - (i + 8 + 64))
      in
      (rest, Some pin)

let without_content_address = split_content_pin

let with_content_address ref_ addr =
  match addr with
  | None -> ref_
  | Some a ->
      let bare, _ = split_content_pin ref_ in
      let suffix = "~" ^ a in
      (match String.index_opt bare '#' with
      | Some i ->
          String.sub bare 0 i ^ suffix
          ^ String.sub bare i (String.length bare - i)
      | None -> bare ^ suffix)

(* ------------------------------------------------------------------ *)
(* Paths *)

let normalize_path raw =
  let raw = String.trim raw in
  let n = String.length raw in
  let start = ref 0 in
  while !start < n && raw.[!start] = '/' do
    incr start
  done;
  let stop = ref n in
  while !stop > !start && raw.[!stop - 1] = '/' do
    decr stop
  done;
  let trimmed = String.sub raw !start (!stop - !start) in
  if trimmed = "" then Error (bad "knowledge page path is required")
  else if String.contains trimmed '\\' then
    Error (bad "knowledge page path must use forward slashes")
  else
    let segments = String.split_on_char '/' trimmed in
    if
      List.exists
        (fun seg -> seg = "" || seg = "." || seg = "..")
        segments
    then Error (bad "knowledge page path must not contain empty, '.' or '..' segments")
    else Ok trimmed

(* ------------------------------------------------------------------ *)
(* Parsing *)


let is_memory_uri_prefix s =
  let n = String.length s in
  (n >= 17 && String.sub s 0 17 = "agentos://memory/")
  || (n >= 17 && String.sub s 0 17 = "decodex://memory/")

let is_thread_handle s =
  String.length s >= 7 && String.sub s 0 7 = "thread:"

let is_requirement s =
  let n = String.length s in
  let prefix_len =
    if n >= 3 && String.sub s 0 3 = "FR-" then Some 3
    else if n >= 4 && String.sub s 0 4 = "INV-" then Some 4
    else None
  in
  match prefix_len with
  | None -> false
  | Some p ->
      n > p && String.for_all (fun c -> is_alnum c || c = '-') (String.sub s p (n - p))

let parse_requirement s =
  if String.length s >= 3 && String.sub s 0 3 = "FR-" then
    { req_kind = Fr; req_id = s }
  else { req_kind = Inv; req_id = s }

let parse_turn_number s =
  if all_digits s then
    match int_of_string_opt s with
    | Some n when n >= 1 -> Ok n
    | _ -> Error (bad "turn number must be a positive integer")
  else Error (bad "turn number must be a positive integer")

(** Strip the fragment [#anchor] from the end of [s]; returns (rest, anchor). *)
let split_fragment s =
  match String.index_opt s '#' with
  | None -> (s, None)
  | Some i ->
      let frag = String.sub s (i + 1) (String.length s - i - 1) in
      (String.sub s 0 i, if frag = "" then None else Some frag)

let parse_memory_uri value pin =
  let rest =
    if String.length value >= 17
       && (String.sub value 0 17 = "agentos://memory/" || String.sub value 0 17 = "decodex://memory/")
    then String.sub value 17 (String.length value - 17)
    else String.sub value (min 17 (String.length value)) (max 0 (String.length value - 17))
  in
  match String.split_on_char '/' rest with
  | [ base; "threads"; thread; turn ] when String.length turn > 5 && String.sub turn 0 5 = "turn-" ->
      let base = decode_segment base in
      let thread = decode_segment thread in
      let turn_s = String.sub turn 5 (String.length turn - 5) in
      if base = "" || not (is_thread_id thread) then
        Error (bad "memory reference has an invalid base or thread id")
      else
        Result.bind (parse_turn_number turn_s) (fun turn ->
            Ok (Memory_turn { base; thread_id = thread; turn; content = pin }))
  | _ ->
      Error
        (bad
           "memory references are agentos://memory/<base>/threads/<threadId>/turn-<n>")

let parse_thread_handle value pin =
  let rest = String.sub value 7 (String.length value - 7) in
  let id, frag = split_fragment rest in
  if not (is_thread_id id) then
    Error (bad "thread handle must be thread:<thread-id>[#turn-<n>]")
  else
    match frag with
    | None -> Ok (Thread { thread_id = id; turn = None; content = pin })
    | Some f ->
        if String.length f > 5 && String.sub f 0 5 = "turn-" then
          Result.bind
            (parse_turn_number (String.sub f 5 (String.length f - 5)))
            (fun turn -> Ok (Thread { thread_id = id; turn = Some turn; content = pin }))
        else Error (bad "thread handle fragment must be turn-<n>")

let parse_uri value pin =
  let scheme_str, after =
    match String.index_opt value ':' with
    | None -> ("", "")
    | Some i -> (String.lowercase_ascii (String.sub value 0 i), String.sub value (i + 1) (String.length value - i - 1))
  in
  let scheme =
    match scheme_str with
    | "agentos" -> Some Agentos
    | "decodex" -> Some Decodex
    | "arboretum" -> Some Arboretum
    | _ -> None
  in
  match scheme with
  | None -> Error (bad ("unknown reference scheme: " ^ value))
  | Some scheme ->
      if String.length after < 2 || String.sub after 0 2 <> "//" then
        Error (bad "reference URI must be scheme://knowledge/… or scheme://memory/…")
      else
        let rest = String.sub after 2 (String.length after - 2) in
        match String.split_on_char '/' rest with
        | "knowledge" :: kb :: "pages" :: path_segments when path_segments <> [] ->
            let kb = decode_segment kb in
            if kb = "" then Error (bad "reference URI must name a knowledge base")
            else
              let path_raw, anchor_raw = split_fragment (String.concat "/" path_segments) in
              let path_decoded =
                String.concat "/" (List.map decode_segment (String.split_on_char '/' path_raw))
              in
              let anchor =
                match anchor_raw with
                | None -> None
                | Some a ->
                    let a = decode_segment a in
                    if a = "" then None else Some a
              in
              Result.bind (normalize_path path_decoded) (fun path ->
                  Ok
                    (Ref
                       {
                         scheme;
                         knowledge_base = kb;
                         remote = None;
                         path;
                         anchor;
                         content = pin;
                       }))
        | _ -> Error (bad "reference URI must be scheme://knowledge/<kb>/pages/<path>")

let parse_handle value pin =
  match String.index_opt value ':' with
  | None | Some 0 -> Error (bad ("not a reference: " ^ value))
  | Some i ->
      let head = String.sub value 0 i in
      let rest = String.sub value (i + 1) (String.length value - i - 1) in
      (match kind_of_string head with
      | Some kind ->
          let rest, frag = split_fragment rest in
          let id, revision =
            match String.rindex_opt rest '@' with
            | Some at when at > 0 && at < String.length rest - 1 ->
                (String.sub rest 0 at, Some (String.sub rest (at + 1) (String.length rest - at - 1)))
            | _ -> (rest, None)
          in
          if id = "" then Error (bad ("handle has no id: " ^ value))
          else
            let anchor =
              match frag with
              | None -> None
              | Some f -> (
                  (* a fragment may be an anchor, turn-<n> or criterion-<n> *)
                  match String.split_on_char '-' f with
                  | [ "turn"; n ] | [ "criterion"; n ] when all_digits n -> Some f
                  | _ -> if f = "" then None else Some f)
            in
            Ok (Handle (kind, id, revision, anchor, pin))
      | None ->
          (* short form: <kb>[:<remote>]:<path>[#anchor] *)
          let kb, remote =
            match String.index_opt head '@' with
            | Some at when at > 0 && at < String.length head - 1 ->
                (String.sub head 0 at, Some (String.sub head (at + 1) (String.length head - at - 1)))
            | _ -> (head, None)
          in
          let path_raw, anchor_raw = split_fragment rest in
          let anchor =
            match anchor_raw with
            | None -> None
            | Some a ->
                let a = decode_segment a in
                if a = "" then None else Some a
          in
          let path_raw = String.concat "/" (List.map decode_segment (String.split_on_char '/' path_raw)) in
          Result.bind (normalize_path path_raw) (fun path ->
              Ok
                (Ref
                   {
                     scheme = Agentos;
                     knowledge_base = kb;
                     remote;
                     path;
                     anchor;
                     content = pin;
                   })))

let parse raw =
  let value = String.trim raw in
  if value = "" then Error (bad "empty reference")
  else
    let unpinned, pin = split_content_pin value in
    if is_requirement unpinned then Ok (Requirement (parse_requirement unpinned))
    else if is_memory_uri_prefix unpinned then parse_memory_uri unpinned pin
    else if is_thread_handle unpinned then parse_thread_handle unpinned pin
    else
      (* URI forms: scheme://… *)
      let uri_like =
        match String.index_opt unpinned ':' with
        | Some i ->
            i + 2 < String.length unpinned
            && unpinned.[i + 1] = '/' && unpinned.[i + 2] = '/'
        | None -> false
      in
      if uri_like then parse_uri unpinned pin
      else parse_handle unpinned pin

(* ------------------------------------------------------------------ *)
(* Printing *)

let page_ref scheme kb path anchor =
  let path_enc = String.concat "/" (List.map encode_segment (String.split_on_char '/' path)) in
  Printf.sprintf "%s://knowledge/%s/pages/%s%s" (string_of_scheme scheme)
    (encode_segment kb) path_enc
    (match anchor with None -> "" | Some a -> "#" ^ encode_segment a)

let print_knowledge k =
  (* canonical output always uses agentos:// *)
  let base =
    match k.remote with
    | None -> page_ref Agentos k.knowledge_base k.path k.anchor
    | Some r ->
        (* a remote is named <kb>@<remote>; the remote is not part of a URI *)
        let name = k.knowledge_base ^ "@" ^ r in
        page_ref Agentos name k.path k.anchor
  in
  with_content_address base k.content

let print = function
  | Handle (kind, id, revision, anchor, content) ->
      let base =
        Printf.sprintf "%s:%s%s%s" (string_of_kind kind) id
          (match revision with None -> "" | Some r -> "@" ^ r)
          (match anchor with None -> "" | Some a -> "#" ^ a)
      in
      with_content_address base content
  | Requirement r -> r.req_id
  | Ref k -> print_knowledge k
  | Memory_turn m ->
      let base =
        Printf.sprintf "agentos://memory/%s/threads/%s/turn-%d"
          (encode_segment m.base) (encode_segment m.thread_id) m.turn
      in
      with_content_address base m.content
  | Thread t ->
      let base =
        Printf.sprintf "thread:%s%s" t.thread_id
          (match t.turn with None -> "" | Some n -> "#turn-" ^ string_of_int n)
      in
      with_content_address base t.content
