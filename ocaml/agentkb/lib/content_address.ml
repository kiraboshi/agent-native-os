(** Content addresses; see the .mli. *)

type t = string

let digest_bytes s = Digestif.SHA256.(to_hex (digest_string s))
let of_bytes s = "sha256:" ^ digest_bytes s

let hex_of_address a =
  if String.length a = 7 + 64 && String.sub a 0 7 = "sha256:" then
    let hex = String.sub a 7 64 in
    if String.for_all (fun c -> (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) hex
    then Some hex
    else None
  else None

let is_valid a = hex_of_address a <> None

let address_of_hash hex =
  match hex_of_address ("sha256:" ^ hex) with
  | Some _ when String.length hex = 64 -> Some ("sha256:" ^ hex)
  | _ -> None

let without_content_address ref_ =
  let n = String.length ref_ in
  let is_hex c = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') in
  let rec find i =
    if i + 8 + 64 > n then None
    else if
      String.sub ref_ i 8 = "~sha256:"
      && (let ok = ref true in
          for j = i + 8 to i + 8 + 63 do
            if not (is_hex ref_.[j]) then ok := false
          done;
          !ok)
      && (i + 8 + 64 = n || ref_.[i + 8 + 64] = '#')
    then Some i
    else find (i + 1)
  in
  match find 0 with
  | None -> (ref_, None)
  | Some i ->
      let pin = "sha256:" ^ String.sub ref_ (i + 8) 64 in
      let rest =
        String.sub ref_ 0 i ^ String.sub ref_ (i + 8 + 64) (n - (i + 8 + 64))
      in
      (rest, Some pin)

let with_content_address ref_ addr =
  match addr with
  | None -> ref_
  | Some a ->
      let bare, _ = without_content_address ref_ in
      let suffix = "~" ^ a in
      (match String.index_opt bare '#' with
      | Some i ->
          String.sub bare 0 i ^ suffix
          ^ String.sub bare i (String.length bare - i)
      | None -> bare ^ suffix)

type section = { anchor : string; level : int; start_pos : int; end_pos : int }

(** Heading anchor: lowercase, strip [^\w\s-], whitespace -> '-', collapse
    and trim dashes (Arboretum knowledgeHeadingAnchor). *)
let heading_anchor text =
  let buf = Buffer.create (String.length text) in
  String.iter
    (fun c ->
      let c = Char.lowercase_ascii c in
      if
        (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c = '_'
        || c = '-' || c = ' ' || c = '\t'
      then Buffer.add_char buf c)
    text;
  let s = String.trim (Buffer.contents buf) in
  let buf = Buffer.create (String.length s) in
  let prev_space = ref false in
  let prev_dash = ref true in
  String.iter
    (fun c ->
      if c = ' ' || c = '\t' then (
        if not !prev_space then (
          Buffer.add_char buf '-';
          prev_space := true;
          prev_dash := true))
      else if c = '-' then (
        if not !prev_dash then (
          Buffer.add_char buf '-';
          prev_dash := true);
        prev_space := false)
      else (
        Buffer.add_char buf c;
        prev_space := false;
        prev_dash := false))
    s;
  let out = Buffer.contents buf in
  let n = ref (String.length out) in
  while !n > 0 && out.[!n - 1] = '-' do
    decr n
  done;
  String.sub out 0 !n

let markdown_sections content =
  let total = String.length content in
  let result = ref [] in
  let seen = Hashtbl.create 16 in
  let fence = ref None in
  let open_ = ref [] in
  let offset = ref 0 in
  let close_sections_to level =
    let closing = List.filter (fun s -> s.level >= level) !open_ in
    let keeping = List.filter (fun s -> s.level < level) !open_ in
    List.iter
      (fun s ->
        let closed = { s with end_pos = !offset } in
        result := closed :: List.filter (fun r -> r.start_pos <> s.start_pos) !result)
      closing;
    open_ := keeping
  in
  let lines = String.split_on_char '\n' content in
  List.iter
    (fun line ->
      let trimmed = String.trim line in
      let fence_char =
        let n = String.length trimmed in
        if n >= 3 && (trimmed.[0] = '`' || trimmed.[0] = '~') then
          let c = trimmed.[0] in
          let k = ref 0 in
          while !k < n && trimmed.[!k] = c do
            incr k
          done;
          if !k >= 3 then Some c else None
        else None
      in
      (match fence_char with
      | Some c -> (
          match !fence with
          | None -> fence := Some c
          | Some f when f = c -> fence := None
          | Some _ -> ())
      | None -> (
          match !fence with
          | Some _ -> ()
          | None ->
              let n = String.length line in
              let k = ref 0 in
              while !k < n && line.[!k] = '#' do
                incr k
              done;
              if
                !k >= 1 && !k <= 6 && !k < n
                && (line.[!k] = ' ' || line.[!k] = '\t')
              then (
                let level = !k in
                let text =
                  let t = String.trim (String.sub line !k (n - !k)) in
                  let m = ref (String.length t) in
                  while !m > 0 && t.[!m - 1] = '#' do
                    decr m
                  done;
                  String.trim (String.sub t 0 !m)
                in
                let base = heading_anchor text in
                let count =
                  match Hashtbl.find_opt seen base with Some c -> c | None -> 0
                in
                Hashtbl.replace seen base (count + 1);
                let anchor =
                  if count = 0 then base
                  else Printf.sprintf "%s-%d" base count
                in
                close_sections_to level;
                let sec =
                  {
                    anchor;
                    level;
                    start_pos = !offset;
                    end_pos = total;
                  }
                in
                open_ := sec :: !open_;
                result := sec :: !result)));
      offset := !offset + String.length line + 1)
    lines;
  let all =
    List.map (fun s -> { s with end_pos = total }) !open_ @ !result
  in
  List.sort
    (fun a b -> compare a.start_pos b.start_pos)
    (List.sort_uniq
       (fun a b ->
         compare (a.start_pos, a.level, a.anchor) (b.start_pos, b.level, b.anchor))
       all)

let section_content content anchor =
  match List.find_opt (fun s -> s.anchor = anchor) (markdown_sections content) with
  | None -> None
  | Some s ->
      let stop = min s.end_pos (String.length content) in
      Some (String.sub content s.start_pos (max 0 (stop - s.start_pos)))

let section_address content anchor =
  match section_content content anchor with
  | None -> None
  | Some bytes -> Some (of_bytes bytes)

let section_addresses content =
  List.map
    (fun s ->
      let stop = min s.end_pos (String.length content) in
      (s.anchor, of_bytes (String.sub content s.start_pos (max 0 (stop - s.start_pos)))))
    (markdown_sections content)

let library_root pages =
  let sorted = List.sort (fun (a, _) (b, _) -> String.compare a b) pages in
  let buf = Buffer.create 256 in
  List.iter
    (fun (path, addr) ->
      Buffer.add_string buf path;
      Buffer.add_char buf '\t';
      Buffer.add_string buf addr;
      Buffer.add_char buf '\n')
    sorted;
  of_bytes (Buffer.contents buf)

let superseded_message ref_ cited current =
  match current with
  | Some c ->
      Printf.sprintf
        "superseded: %s now holds other content (cited ~%s; current is ~%s). Read the current version or the cited one from history."
        ref_ cited c
  | None ->
      Printf.sprintf "unavailable: %s no longer has the cited content ~%s." ref_
        cited
