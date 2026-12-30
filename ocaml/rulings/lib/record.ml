(** Recording under a scope: record-v2 rendering and parsing, immutability
    of headers, and the guarded write path.

    Port of rulings' src/lib/record.mjs (the scoped subset). *)

open Util

let split_header = Scope.split_header
let header_field = Scope.header_field

let format_v1 = "record-v1"
let format_v2 = "record-v2"

type option_ = { label : string; description : string option; picked : bool }

type rec_ = {
  date : string;
  decider : string option;
  session : string;
  message : string;
  kind : string;          (* typed | picked *)
  words : string;
  question : string;
  options : option_ list;
  aliases : string list;
  scope : string option;
  type_ : string option;
  policy : string option;
  authority : string option;
  rules_version : int;
  applies_to : (string * string) list;
  depends_on : string list;
  constrained_by : string list;
  supersedes_list : string list;
  overrides : string list;
  narrows : string list;
  exceptions : string list;
  verification : string list;
  rules : string option;
}

let empty_rec date =
  {
    date;
    decider = None;
    session = "";
    message = "";
    kind = "typed";
    words = "";
    question = "";
    options = [];
    aliases = [];
    scope = None;
    type_ = None;
    policy = None;
    authority = None;
    rules_version = 1;
    applies_to = [];
    depends_on = [];
    constrained_by = [];
    supersedes_list = [];
    overrides = [];
    narrows = [];
    exceptions = [];
    verification = [];
    rules = None;
  }

let option_of_yojson j =
  let label = match Json.string_opt "label" j with Some s -> s | None -> "" in
  let description = Json.string_opt "description" j in
  let picked = match Json.bool_opt "picked" j with Some b -> b | None -> false in
  { label; description; picked }

let rec_of_yojson (j : Yojson.Safe.t) : rec_ =
  let s k = Json.string_opt k j in
  let list k = match Json.list_opt k j with Some l -> List.filter_map (function `String x -> Some x | _ -> None) l | None -> [] in
  let r = empty_rec (match s "date" with Some d -> d | None -> "") in
  let applies =
    match Json.member_opt "appliesTo" j with
    | Some (`Assoc fields) ->
        List.map (fun (k, v) -> (k, match v with `List l -> String.concat ", " (List.filter_map (function `String x -> Some x | _ -> None) l) | `String x -> x | _ -> "")) fields
    | _ -> []
  in
  {
    r with
    decider = s "decider";
    session = (match s "session" with Some x -> x | None -> "");
    message = (match s "message" with Some x -> x | None -> "");
    kind = (match s "kind" with Some x -> x | None -> "typed");
    words = (match s "words" with Some x -> x | None -> "");
    question = (match s "question" with Some x -> x | None -> "");
    options = (match Json.list_opt "options" j with Some l -> List.map option_of_yojson l | None -> []);
    aliases = list "aliases";
    scope = s "scope";
    type_ = s "type";
    policy = s "policy";
    authority = s "authority";
    rules_version = (match Json.int_opt "rulesVersion" j with Some n -> n | None -> 1);
    applies_to = applies;
    depends_on = list "dependsOn";
    constrained_by =
      (match Json.list_opt "constrainedBy" j with
      | Some l -> List.map (function `String x -> x | `Assoc _ as o -> (match Json.string_opt "id" o with Some x -> x | None -> "") | _ -> "") l
      | None -> []);
    supersedes_list = list "supersedes";
    overrides =
      (match Json.list_opt "overrides" j with
      | Some l -> List.map (function `String x -> x | `Assoc _ as o -> (match Json.string_opt "id" o with Some x -> x | None -> "") | _ -> "") l
      | None -> []);
    narrows =
      (match Json.list_opt "narrows" j with Some l -> List.map (function `String x -> x | `Assoc _ as o -> (match Json.string_opt "id" o with Some x -> x | None -> "") | _ -> "") l | None -> []);
    exceptions =
      (match Json.list_opt "exceptions" j with Some l -> List.map (function `String x -> x | `Assoc _ as o -> (match Json.string_opt "id" o with Some x -> x | None -> "") | _ -> "") l | None -> []);
    verification = list "verification";
    rules = s "rules";
  }

let validate_options (r : rec_) : string option =
  if List.exists (fun o -> trim o.label = "") r.options then Some "every option shown needs a non-empty string label" else None

(** Missing required fields (the scoped subset of record.mjs validate). *)
let validate (r : rec_) : string list =
  let missing = ref [] in
  let add s = missing := s :: !missing in
  if norm_ws r.words = "" then add "words (verbatim words, or the label of the picked option)";
  if norm_ws r.question = "" then add "question (the exact question answered)";
  (match validate_options r with Some e -> add e | None -> ());
  if r.kind = "picked" && r.options = [] then add "options (every option shown, for a picked answer)";
  if r.kind <> "typed" && r.kind <> "picked" then add "kind must be typed or picked";
  if r.kind = "picked" && r.options <> [] && not (List.exists (fun o -> o.picked) r.options) then
    add "options: mark the picked option with \"picked\": true";
  if norm_ws r.session = "" then add "session (the conversation or session ID)";
  if norm_ws r.message = "" then add "message (a stable message ID or transcript line pointer)";
  List.rev !missing

(* ---------- ids ---------- *)

let norm (s : string) = norm_ws s

let ruling_id (r : rec_) : string =
  let day = String.concat "" (String.split_on_char '-' (String.sub r.date 0 (min 10 (String.length r.date)))) in
  if String.length day <> 8 then failwith "record needs a date (YYYY-MM-DD)";
  let input = String.concat "\000" [ norm r.words; norm r.question; r.session; r.message ] in
  let digest = Digestif.SHA256.digest_string input |> Digestif.SHA256.to_raw_string in
  let hex = "0123456789abcdef" in
  let b = Buffer.create 6 in
  for i = 0 to 5 do
    let byte = Char.code digest.[i] in
    Buffer.add_char b hex.[byte lsr 4];
    Buffer.add_char b hex.[byte land 0xf]
  done;
  Printf.sprintf "r-%s-%s" day (Buffer.contents b)

(* ---------- rendering ---------- *)

let bq (s : string) : string = split_lines s |> List.map (fun l -> "> " ^ l) |> String.concat "\n"

let recommended (o : option_) = contains o.label "(Recommended)" || contains o.label "(recommended)"

let render_record (id : string) (r : rec_) ?(status = "in force") () : string =
  let opts =
    List.map
      (fun o ->
        Printf.sprintf "- %s%s%s%s" o.label
          (match o.description with Some d -> ": " ^ d | None -> "")
          (if o.picked then " **(picked)**" else "")
          (if recommended o then " (marked recommended)" else ""))
      r.options
  in
  let decider = match r.decider with Some d -> norm_ws d | None -> "" in
  let scoped = r.scope <> None || r.type_ <> None || r.policy <> None in
  let header =
    if scoped then
      Printf.sprintf "---\nstatus: %s\nscope: %s\ntype: %s\npolicy: %s\ndecided: %s\n%s%s\n---" status
        (match r.scope with Some s -> s | None -> "root")
        (match r.type_ with Some t -> t | None -> "ruling")
        (match r.policy with Some p -> p | None -> "narrowable")
        (String.sub r.date 0 (min 10 (String.length r.date)))
        (if decider = "" then "" else Printf.sprintf "decider: %s\n" decider)
        (Printf.sprintf "authority: %s\nrules: %d" (match r.authority with Some a -> a | None -> r.kind) r.rules_version)
    else Printf.sprintf "---\nstatus: %s\n---" status
  in
  let top =
    [
      header;
      Printf.sprintf "<!-- Ruling %s. Everything below the status header is immutable; check refuses any change to it. -->" id;
      Printf.sprintf "# Ruling %s" id;
      "";
      Printf.sprintf "Ruled %s%s%s." r.date (if decider = "" then "" else " by " ^ decider)
        (if r.kind = "picked" then ", by picking an option an agent wrote" else ", in typed words");
      "";
      "## Words";
      "";
      bq r.words;
      "";
      "## The question";
      "";
      bq r.question;
      "";
    ]
  in
  let options_section = if opts = [] then [] else [ "## Options shown"; "" ] @ opts @ [ "" ] in
  let scoped_sections =
    if not scoped then []
    else
      (if r.applies_to = [] then [] else [ "## Applies to"; "" ] @ List.map (fun (k, v) -> Printf.sprintf "%s: %s" k v) r.applies_to @ [ "" ])
      @ (if r.depends_on = [] then [] else [ "## Depends on"; "" ] @ List.map (fun x -> "- " ^ x) r.depends_on @ [ "" ])
      @ (if r.constrained_by = [] then [] else [ "## Constrained by"; "" ] @ List.map (fun x -> "- " ^ x) r.constrained_by @ [ "" ])
      @ (if r.supersedes_list = [] then [] else [ "## Supersedes"; "" ] @ List.map (fun x -> "- " ^ x) r.supersedes_list @ [ "" ])
      @ (if r.overrides = [] && r.narrows = [] then []
         else
           [ "## Overrides / Narrows"; "" ]
           @ List.map (fun x -> Printf.sprintf "- %s (overrides: parent)" x) r.overrides
           @ List.map (fun x -> Printf.sprintf "- %s (narrows: parent)" x) r.narrows
           @ [ "" ])
      @ (if r.exceptions = [] then [] else [ "## Exceptions"; "" ] @ List.map (fun x -> "- " ^ x) r.exceptions @ [ "" ])
      @ (if r.verification = [] then [] else [ "## Verification"; "" ] @ List.map (fun x -> "- " ^ x) r.verification @ [ "" ])
      @ (match r.rules with Some rules when trim rules <> "" -> [ "## Rules"; ""; "~~~rulings"; trim rules; "~~~"; "" ] | _ -> [])
  in
  let machine =
    [
      "## Record";
      "";
      Printf.sprintf "- id: %s" id;
      Printf.sprintf "- format: %s" (if scoped then format_v2 else format_v1);
      Printf.sprintf "- date: %s" r.date;
    ]
    @ (if decider = "" then [] else [ Printf.sprintf "- decider: %s" decider ])
    @ [
        Printf.sprintf "- kind: %s" (if r.kind = "" then "typed" else r.kind);
        Printf.sprintf "- aliases: %s" (if r.aliases = [] then "none" else String.concat ", " r.aliases);
        Printf.sprintf "- session: %s" r.session;
        Printf.sprintf "- message: %s" r.message;
        "";
      ]
  in
  String.concat "\n" (top @ options_section @ scoped_sections @ machine)

(* ---------- parsing any ruling or proposal file ---------- *)

type parsed = {
  name : string;
  path : string;
  status : string;
  is_new : bool;
  words : string;
  question : string;
  options : string list;
  picked_option : string option;
  date : string;
  decider : string option;
  kind : string;
  scope : string;
  type_ : string;
  policy : string;
  src : string;
}

let quotes (s : string) : string =
  split_lines s
  |> List.filter (fun l -> starts_with ~prefix:">" l)
  |> List.map (fun l -> if String.length l >= 2 && l.[1] = ' ' then String.sub l 2 (String.length l - 2) else String.sub l 1 (String.length l - 1))
  |> String.concat "\n" |> trim

let section_of (body : string) (name : string) : string =
  let re = Str.regexp ("\n## " ^ name ^ "[^\n]*\n") in
  match (try Some (Str.search_forward re body 0) with Not_found -> None) with
  | None -> ""
  | Some _ ->
      let start = Str.match_end () in
      let rest = String.sub body start (String.length body - start) in
      let next = try Some (Str.search_forward (Str.regexp "\n## ") rest 0) with Not_found -> None in
      (match next with Some j -> String.sub rest 0 j | None -> rest)

let parse_ruling_file (path : string) : parsed =
  let src = read_file path in
  let header, body0 = split_header src in
  let body = "\n" ^ body0 in
  let h k = Scope.header_field header k in
  let field k =
    let re = Str.regexp ("^- " ^ k ^ ": *\\(.*\\)$") in
    try
      ignore (Str.search_forward re body 0);
      trim (Str.matched_group 1 body)
    with Not_found -> ""
  in
  let is_new = field "format" = format_v1 || field "format" = format_v2 in
  let name = Filename.remove_extension (Filename.basename path) in
  let words = if is_new then quotes (section_of body "Words") else quotes (section_of body "Words") in
  let qsec = if is_new then section_of body "The question" else section_of body "Question" in
  let qparagraphs = Str.split (Str.regexp "\n\n") qsec in
  let question =
    let q = match List.find_opt (fun p -> String.length p > 1 && p.[0] = '>' || contains p "\n>") qparagraphs with Some p -> p | None -> qsec in
    let qq = quotes q in
    if qq <> "" then qq
    else
      try
        ignore (Str.search_forward (Str.regexp "^\\(missing[^)]*\\)$") qsec 0);
        Str.matched_group 1 qsec
      with Not_found -> ""
  in
  let options =
    (if is_new then section_of body "Options shown" else qsec) |> split_lines
    |> List.filter_map (fun l -> if starts_with ~prefix:"- " l then Some (String.sub l 2 (String.length l - 2)) else None)
  in
  let picked_options =
    options
    |> List.filter (fun o -> contains o "**(picked)**" || contains o "(picked)")
    |> List.map (fun o ->
           let o = Str.global_replace (Str.regexp "\\*\\*(picked)\\*\\*") "" o in
           let o = Str.global_replace (Str.regexp "(picked)") "" o in
           let o = Str.global_replace (Str.regexp "(marked recommended)") "" o in
           trim o)
    |> List.filter (fun o -> o <> "")
  in
  let picked_option = if picked_options = [] then None else Some (String.concat "; " picked_options) in
  let date =
    let d = field "date" in
    let d = if String.length d > 10 then String.sub d 0 10 else d in
    if d <> "" then d
    else
      try
        ignore (Str.search_forward (Str.regexp "Ruled \\([0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]\\)") src 0);
        Str.matched_group 1 src
      with Not_found -> ""
  in
  {
    name;
    path;
    status = (match h "status" with Some s -> s | None -> "");
    is_new;
    words;
    question;
    options;
    picked_option;
    date;
    decider = (match field "decider" with "" -> h "decider" | d -> Some d);
    kind = field "kind";
    scope = (match h "scope" with Some s -> s | None -> "root");
    type_ = (match h "type" with Some s -> s | None -> "ruling");
    policy = (match h "policy" with Some s -> s | None -> "narrowable");
    src;
  }

(* ---------- immutability of record-v2 headers ---------- *)

let immutable_fields = [ "scope"; "type"; "decided"; "decider"; "authority" ]

(** For record-v2 files the immutable header fields must match the commit
    that added the ruling; policy may only tighten. Returns error strings. *)
let check_body_immutability (root : string) : string list =
  let errors = ref [] in
  let add s = errors := s :: !errors in
  let log_out =
    match git_out ~root [ "log"; "--diff-filter=A"; "--format=%x00%H"; "--name-only"; "--"; "rulings" ] with
    | Ok s -> s
    | Error _ -> ""
  in
  (* first-add map: path -> commit *)
  let first_add = Hashtbl.create 64 in
  let cur = ref None in
  List.iter
    (fun line ->
      let line = trim line in
      if String.length line > 0 && line.[0] = '\000' then cur := Some (String.sub line 1 (String.length line - 1))
      else if line <> "" then (match !cur with Some sha -> if not (Hashtbl.mem first_add line) then Hashtbl.add first_add line sha | None -> ()))
    (split_lines log_out);
  Hashtbl.iter
    (fun rel sha ->
      if ends_with ~suffix:".md" rel then
        match git_out ~root [ "show"; Printf.sprintf "%s:%s" sha rel ] with
        | Error _ -> ()
        | Ok orig -> (
            let oh, _ = split_header orig in
            if header_field oh "scope" = None then () (* record-v1: legacy rules only *)
            else
              let cur_src = try read_file (Filename.concat root rel) with _ -> "" in
              let ch, _ = split_header cur_src in
              List.iter
                (fun k ->
                  let a = header_field oh k and b = header_field ch k in
                  if a <> b then
                    add
                      (Printf.sprintf "%s: immutable header field \"%s\" changed since %s (%s -> %s)" rel k
                         (String.sub sha 0 (min 10 (String.length sha)))
                         (match a with Some x -> x | None -> "null")
                         (match b with Some x -> x | None -> "null")))
                immutable_fields;
              let pa = header_field oh "policy" and pb = header_field ch "policy" in
              if pa <> pb then
                let ra = match pa with Some p -> Scope.policy_rank p | None -> 0 in
                let rb = match pb with Some p -> Scope.policy_rank p | None -> 0 in
                if not (rb > ra) then
                  add
                    (Printf.sprintf "%s: policy may only tighten (%s -> %s)" rel
                       (match pa with Some x -> x | None -> "null")
                       (match pb with Some x -> x | None -> "null"))))
    first_add;
  List.rev !errors
