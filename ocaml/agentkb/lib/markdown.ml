(** Markdown structure via cmarkit; see the .mli. *)

type heading = { level : int; text : string; anchor : string; line : int }

let is_alnum c =
  (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')

let anchor_of_text text =
  let buf = Buffer.create (String.length text) in
  String.iter
    (fun c ->
      let c = Char.lowercase_ascii c in
      if is_alnum c || c = '_' then Buffer.add_char buf c
      else if c = ' ' || c = '\t' || c = '\n' || c = '\r' then
        Buffer.add_char buf ' '
      else if c = '-' then Buffer.add_char buf '-')
    text;
  let s = Buffer.contents buf in
  let buf = Buffer.create (String.length s) in
  let prev_dash = ref true in
  String.iter
    (fun c ->
      if c = ' ' then (
        if not !prev_dash then (
          Buffer.add_char buf '-';
          prev_dash := true))
      else if c = '-' then (
        if not !prev_dash then (
          Buffer.add_char buf '-';
          prev_dash := true))
      else (
        Buffer.add_char buf c;
        prev_dash := false))
    s;
  let out = Buffer.contents buf in
  let n = ref (String.length out) in
  while !n > 0 && out.[!n - 1] = '-' do
    decr n
  done;
  String.sub out 0 !n

(** Walk inlines collecting plain text. *)
let inline_text (inline : Cmarkit.Inline.t) : string =
  let buf = Buffer.create 32 in
  let folder =
    Cmarkit.Folder.make
      ~inline:(fun folder _acc (i : Cmarkit.Inline.t) ->
        match i with
        | Cmarkit.Inline.Text (t, _) ->
            Buffer.add_string buf t;
            `Default
        | Cmarkit.Inline.Code_span (c, _) ->
            Buffer.add_string buf (Cmarkit.Inline.Code_span.code c);
            `Default
        | Cmarkit.Inline.Break _ ->
            Buffer.add_char buf ' ';
            `Default
        | Cmarkit.Inline.Image (l, _) ->
            let _ = Cmarkit.Folder.fold_inline folder () (Cmarkit.Inline.Link.text l) in
            `Default
        | _ -> `Default)
      ()
  in
  let _ = Cmarkit.Folder.fold_inline folder () inline in
  Buffer.contents buf

let plain_text s =
  let doc = Cmarkit.Doc.of_string ~locs:true s in
  let buf = Buffer.create (String.length s) in
  let folder =
    Cmarkit.Folder.make
      ~block:(fun _folder _acc (b : Cmarkit.Block.t) ->
        (match b with
        | Cmarkit.Block.Paragraph (p, _) ->
            Buffer.add_string buf (inline_text (Cmarkit.Block.Paragraph.inline p));
            Buffer.add_char buf ' '
        | Cmarkit.Block.Heading (h, _) ->
            Buffer.add_string buf (inline_text (Cmarkit.Block.Heading.inline h));
            Buffer.add_char buf ' '
        | _ -> ());
        `Default)
      ()
  in
  let _ = Cmarkit.Folder.fold_doc folder () doc in
  Buffer.contents buf

let word_count content =
  let text = plain_text content in
  let count = ref 0 in
  let in_word = ref false in
  String.iter
    (fun c ->
      if is_alnum c || c = '_' then (
        if not !in_word then incr count;
        in_word := true)
      else in_word := false)
    text;
  !count

let headings content =
  let doc = Cmarkit.Doc.of_string ~locs:true content in
  let seen = Hashtbl.create 16 in
  let result = ref [] in
  let folder =
    Cmarkit.Folder.make
      ~block:(fun _folder _acc (b : Cmarkit.Block.t) ->
        match b with
        | Cmarkit.Block.Heading (h, _) ->
            let level = Cmarkit.Block.Heading.level h in
            let text = String.trim (inline_text (Cmarkit.Block.Heading.inline h)) in
            let base = anchor_of_text text in
            let base = if base = "" then "section" else base in
            let count = match Hashtbl.find_opt seen base with Some c -> c | None -> 0 in
            Hashtbl.replace seen base (count + 1);
            let anchor = if count = 0 then base else Printf.sprintf "%s-%d" base count in
            let line, _ = Cmarkit.Textloc.first_line (Cmarkit.Meta.textloc (Cmarkit.Inline.meta (Cmarkit.Block.Heading.inline h))) in
            result := { level; text; anchor; line } :: !result;
            `Default
        | _ -> `Default)
      ()
  in
  let _ = Cmarkit.Folder.fold_doc folder () doc in
  List.rev !result

type link_kind = Internal_page | Same_page_anchor | File_resource | External | Cross_kb

let string_of_kind = function
  | Internal_page -> "internal_page"
  | Same_page_anchor -> "same_page_anchor"
  | File_resource -> "file_resource"
  | External -> "external"
  | Cross_kb -> "cross_kb"

type link = { raw : string; label : string; target : string; line : int; context : string; kind : link_kind }

let truncate_context n s =
  if String.length s <= n then s else String.sub s 0 n

let line_text content line =
  let lines = String.split_on_char '\n' content in
  match List.nth_opt lines (line - 1) with
  | None -> ""
  | Some l -> truncate_context 200 (String.trim l)

let scheme_prefix s =
  (* returns Some scheme (lowercased) when s starts with [a-z][a-z0-9+.-]*: *)
  match String.index_opt s ':' with
  | None -> None
  | Some i ->
      let head = String.sub s 0 i in
      if
        String.length head >= 1
        && (let c = Char.lowercase_ascii head.[0] in
            c >= 'a' && c <= 'z')
        && String.for_all
             (fun c ->
               let c = Char.lowercase_ascii c in
               (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c = '+' || c = '.' || c = '-')
             head
      then Some (String.lowercase_ascii head)
      else None

let classify target =
  let trimmed = String.trim target in
  if trimmed = "" then Same_page_anchor
  else
    match scheme_prefix trimmed with
    | Some "agentos" | Some "decodex" | Some "arboretum" -> Cross_kb
    | Some "http" | Some "https" | Some "mailto" | Some "ftp" | Some "tel" -> External
    | Some _ -> Cross_kb
    | None ->
        if trimmed.[0] = '#' then Same_page_anchor
        else if trimmed.[0] = '/' || trimmed.[0] = '.' then File_resource
        else if String.contains trimmed ':' then Cross_kb
        else File_resource

let links content =
  let doc = Cmarkit.Doc.of_string ~locs:true content in
  let defs = Cmarkit.Doc.defs doc in
  let result = ref [] in
  let add ~raw ~label ~target ~meta =
    let line, _ = Cmarkit.Textloc.first_line (Cmarkit.Meta.textloc meta) in
    result :=
      {
        raw;
        label = String.trim label;
        target = String.trim target;
        line;
        context = line_text content line;
        kind = classify target;
      }
      :: !result
  in
  let folder =
    Cmarkit.Folder.make
      ~inline:(fun _folder _acc (i : Cmarkit.Inline.t) ->
        let meta = Cmarkit.Inline.meta ~ext:(fun (_ : Cmarkit.Inline.t) -> Cmarkit.Meta.none) i in
        match i with
        | Cmarkit.Inline.Link (l, _) ->
            let label = inline_text (Cmarkit.Inline.Link.text l) in
            let dest =
              match Cmarkit.Inline.Link.reference l with
              | `Inline (ld, _) -> (
                  match Cmarkit.Link_definition.dest ld with
                  | Some (d, _) -> Some d
                  | None -> None)
              | `Ref _ -> (
                  match Cmarkit.Inline.Link.reference_definition defs l with
                  | Some (Cmarkit.Link_definition.Def (ld, _)) -> (
                      match Cmarkit.Link_definition.dest ld with
                      | Some (d, _) -> Some d
                      | None -> None)
                  | _ -> None)
            in
            (match dest with
            | Some d ->
                add ~raw:("[" ^ label ^ "](" ^ d ^ ")") ~label ~target:d ~meta
            | None -> ());
            `Default
        | Cmarkit.Inline.Autolink (a, _) ->
            let url, _ = Cmarkit.Inline.Autolink.link a in
            add ~raw:("<" ^ url ^ ">") ~label:url ~target:url ~meta;
            `Default
        | _ -> `Default)
      ()
  in
  let _ = Cmarkit.Folder.fold_doc folder () doc in
  List.rev !result
