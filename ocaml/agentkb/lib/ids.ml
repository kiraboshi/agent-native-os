(** Base names, slugs and identifiers. *)

type slug = string

let slug_re = Str.regexp "^[a-z0-9][a-z0-9-]*$"

let is_slug (s : string) : bool =
  String.length s >= 1 && String.length s <= 40 && Str.string_match slug_re s 0
  && Str.match_end () = String.length s

(** Normalise a project name into a slug: lower-case, non-alphanumerics to
    ['-'], collapse and trim ['-'], cut to 40 chars. Returns [None] when
    nothing usable remains. *)
let slug_of_name (name : string) : slug option =
  let buf = Buffer.create (String.length name) in
  let prev_dash = ref true in
  String.iter
    (fun c ->
      let lc = Char.lowercase_ascii c in
      if (lc >= 'a' && lc <= 'z') || (lc >= '0' && lc <= '9') then (
        Buffer.add_char buf lc;
        prev_dash := false)
      else if not !prev_dash then (
        Buffer.add_char buf '-';
        prev_dash := true))
    name;
  let s = Buffer.contents buf in
  let s =
    let n = ref (String.length s) in
    while !n > 0 && s.[!n - 1] = '-' do
      decr n
    done;
    String.sub s 0 !n
  in
  let s = if String.length s > 40 then String.sub s 0 40 else s in
  let s =
    let n = ref (String.length s) in
    while !n > 0 && s.[!n - 1] = '-' do
      decr n
    done;
    String.sub s 0 !n
  in
  if s = "" then None else Some s

let memory_base_name (slug : slug) : string = slug ^ "-sessions"

(** Random 16-byte hex id (for tokens, jobs). *)
let random_hex (n_bytes : int) : string =
  let b = Bytes.create n_bytes in
  let fd = Unix.openfile "/dev/urandom" [ Unix.O_RDONLY ] 0 in
  Fun.protect
    ~finally:(fun () -> Unix.close fd)
    (fun () ->
      let rec loop off =
        if off < n_bytes then
          let r = Unix.read fd b off (n_bytes - off) in
          if r > 0 then loop (off + r) else failwith "urandom short read"
      in
      loop 0);
  let hex = "0123456789abcdef" in
  String.init (2 * n_bytes) (fun i ->
      let byte = Char.code (Bytes.get b (i / 2)) in
      let nib = if i mod 2 = 0 then byte lsr 4 else byte land 0xf in
      hex.[nib])
