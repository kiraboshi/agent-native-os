(* Small helpers shared by the llmproxy library: hashing, JSON access,
   file locks and atomic JSON files. *)

let hex_of_bytes s =
  let b = Buffer.create (String.length s * 2) in
  String.iter (fun c -> Buffer.add_string b (Printf.sprintf "%02x" (Char.code c))) s;
  Buffer.contents b

let sha256_hex s = Digestif.SHA256.(to_hex (digest_string s))

(* The local UTC offset only changes at DST transitions, so recompute it at
   most once a minute per domain instead of calling localtime+gmtime for
   every ledger record. *)
let tz_offset : (int * int) ref Domain.DLS.key =
  Domain.DLS.new_key (fun () -> ref (-1, 0))

let current_tz_offset now =
  let slot = Domain.DLS.get tz_offset in
  let minute = int_of_float (now /. 60.0) in
  match !slot with
  | (m, off) when m = minute -> off
  | _ ->
    let t = Unix.localtime now in
    let ut = Unix.gmtime now in
    let to_secs tm = tm.Unix.tm_hour * 3600 + tm.Unix.tm_min * 60 + tm.Unix.tm_sec in
    let diff = to_secs t - to_secs ut in
    let off =
      if diff > 43200 then diff - 86400 else if diff < -43200 then diff + 86400 else diff
    in
    slot := (minute, off);
    off

(* Formatted timestamp cached per second: records are group-committed, so
   many share a second and reuse the string instead of re-running localtime
   and Printf.sprintf (~2.5us) for every record. *)
let iso_cache : (int * string) ref Domain.DLS.key =
  Domain.DLS.new_key (fun () -> ref (-1, ""))

let now_iso () =
  let now = Unix.time () in
  let sec = int_of_float now in
  let slot = Domain.DLS.get iso_cache in
  match !slot with
  | (s, str) when s = sec -> str
  | _ ->
    let t = Unix.localtime now in
    let off = current_tz_offset now in
    let sign = if off < 0 then '-' else '+' in
    let off = abs off in
    let str =
      Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02d%c%02d%02d"
        (t.Unix.tm_year + 1900) (t.Unix.tm_mon + 1) t.Unix.tm_mday
        t.Unix.tm_hour t.Unix.tm_min t.Unix.tm_sec sign (off / 3600)
        (off mod 3600 / 60)
    in
    slot := (sec, str);
    str

(* Canonical JSON: keys sorted, no whitespace. Output is byte-identical to
   yojson's writer for the same value (strings escaped the same way), but
   scalar values are written directly instead of via Yojson.Basic.to_string,
   which dominated per-request cost for ledger records. *)
let add_escaped_string (buf : Buffer.t) (s : string) : unit =
  Buffer.add_char buf '"';
  let n = String.length s in
  let start = ref 0 in
  let i = ref 0 in
  while !i < n do
    let c = String.unsafe_get s !i in
    let code = Char.code c in
    if c = '"' || c = '\\' || code < 0x20 || code = 0x7f then begin
      if !i > !start then Buffer.add_substring buf s !start (!i - !start);
      (match c with
       | '"' -> Buffer.add_string buf "\\\""
       | '\\' -> Buffer.add_string buf "\\\\"
       | '\n' -> Buffer.add_string buf "\\n"
       | '\r' -> Buffer.add_string buf "\\r"
       | '\t' -> Buffer.add_string buf "\\t"
       | '\b' -> Buffer.add_string buf "\\b"
       | '\012' -> Buffer.add_string buf "\\f"
       | _ ->
         Buffer.add_string buf "\\u00";
         Buffer.add_char buf "0123456789abcdef".[code lsr 4];
         Buffer.add_char buf "0123456789abcdef".[code land 0xf]);
      start := !i + 1
    end;
    incr i
  done;
  if !start < n then Buffer.add_substring buf s !start (n - !start);
  Buffer.add_char buf '"'

(* Floats are delegated to yojson so the byte output (and therefore the
   ledger hash) matches the Python implementation exactly; records contain
   only a handful of floats, so this is not a hot spot. *)
let add_float (buf : Buffer.t) (f : float) : unit =
  Buffer.add_string buf (Yojson.Basic.to_string (`Float f))

let rec add_value (buf : Buffer.t) = function
  | `Assoc kvs ->
    Buffer.add_char buf '{';
    let kvs = List.sort (fun (a, _) (b, _) -> String.compare a b) kvs in
    List.iteri (fun i (k, v) ->
        if i > 0 then Buffer.add_char buf ',';
        add_escaped_string buf k;
        Buffer.add_char buf ':';
        add_value buf v) kvs;
    Buffer.add_char buf '}'
  | `List xs ->
    Buffer.add_char buf '[';
    List.iteri (fun i v -> if i > 0 then Buffer.add_char buf ','; add_value buf v) xs;
    Buffer.add_char buf ']'
  | `String s -> add_escaped_string buf s
  | `Int i -> Buffer.add_string buf (string_of_int i)
  | `Intlit s -> Buffer.add_string buf s
  | `Float f -> add_float buf f
  | `Bool true -> Buffer.add_string buf "true"
  | `Bool false -> Buffer.add_string buf "false"
  | `Null -> Buffer.add_string buf "null"
  | `Tuple _ | `Variant _ ->
    (* Yojson.Basic.t has no tuple/variant values; fail loudly rather than
       emitting invalid JSON if one ever reaches the canonical writer. *)
    failwith "canonical_json: unsupported JSON value"

let canonical_json (j : Yojson.Basic.t) : string =
  let buf = Buffer.create 256 in
  add_value buf j;
  Buffer.contents buf

(* Serialize an association in canonical (sorted-key) order and return the
   offset at which ",<field>" can be inserted so the result is still sorted
   (the position right before the comma that precedes the first key greater
   than "hash", or before the closing brace). *)
let canonical_assoc_with_splice_point (kvs : (string * Yojson.Basic.t) list)
    : string * int =
  let sorted = List.sort (fun (a, _) (b, _) -> String.compare a b) kvs in
  let buf = Buffer.create 256 in
  Buffer.add_char buf '{';
  let splice = ref (-1) in
  List.iteri (fun i (k, v) ->
      if !splice < 0 && String.compare k "hash" > 0 then splice := Buffer.length buf;
      if i > 0 then Buffer.add_char buf ',';
      add_escaped_string buf k;
      Buffer.add_char buf ':';
      add_value buf v) sorted;
  if !splice < 0 then splice := Buffer.length buf;
  Buffer.add_char buf '}';
  let body = Buffer.contents buf in
  (body, !splice)

(* Naive substring search; [needle] is short in every call site here. *)
let contains_substring ~(needle : string) (haystack : string) : bool =
  let nl = String.length needle and hl = String.length haystack in
  if nl = 0 then true
  else if nl > hl then false
  else begin
    let found = ref false in
    let i = ref 0 in
    while not !found && !i <= hl - nl do
      let j = ref 0 in
      while !j < nl && String.unsafe_get haystack (!i + !j) = String.unsafe_get needle !j do
        incr j
      done;
      if !j = nl then found := true else incr i
    done;
    !found
  end

let json_string (s : string) : string =
  let buf = Buffer.create (String.length s + 2) in
  add_escaped_string buf s;
  Buffer.contents buf

(* Extract a few top-level fields from a JSON object without parsing the
   rest of the document. LLM request bodies are large (prompts) and the proxy
   only needs "model" and "stream"; a full parse costs ~10us per 2KB of body.
   Returns the raw JSON text of each requested field's value (None if the
   document is not an object, the field is absent, or the input is malformed;
   callers still validate what they decode). *)
let top_level_raw_fields (wanted : string list) (s : string) : (string * string) list =
  let n = String.length s in
  let is_ws c = c = ' ' || c = '\t' || c = '\n' || c = '\r' in
  let skip_ws i = let j = ref i in while !j < n && is_ws s.[!j] do incr j done; !j in
  (* skip a JSON string starting at the opening quote; returns index after it *)
  let skip_string i =
    let j = ref (i + 1) in
    let fin = ref false in
    while not !fin && !j < n do
      match s.[!j] with
      | '"' -> fin := true; incr j
      | '\\' -> j := !j + 2
      | _ -> incr j
    done;
    !j
  in
  (* skip any JSON value starting at i; returns index after it *)
  let skip_value i =
    let i = skip_ws i in
    if i >= n then i
    else match s.[i] with
      | '"' -> skip_string i
      | '{' | '[' ->
        let depth = ref 0 in
        let j = ref i in
        let fin = ref false in
        while not !fin && !j < n do
          (match s.[!j] with
           | '"' -> j := skip_string !j
           | '{' | '[' -> incr depth; incr j
           | '}' | ']' ->
             decr depth;
             incr j;
             if !depth = 0 then fin := true
           | _ -> incr j)
        done;
        !j
      | _ ->
        let j = ref i in
        while !j < n && not (is_ws s.[!j]) && s.[!j] <> ',' && s.[!j] <> '}' && s.[!j] <> ']' do
          incr j
        done;
        !j
  in
  let i0 = skip_ws 0 in
  if i0 >= n || s.[i0] <> '{' then []
  else begin
    let acc = ref [] in
    let i = ref (skip_ws (i0 + 1)) in
    let done_ = ref (!i >= n || s.[!i] = '}') in
    while not !done_ do
      if !i >= n || s.[!i] <> '"' then done_ := true
      else begin
        let ks = !i in
        let ke = skip_string ks in
        let raw_key = String.sub s (ks + 1) (max 0 (ke - ks - 2)) in
        let key =
          if String.contains raw_key '\\' then
            (try match Yojson.Basic.from_string ("\"" ^ raw_key ^ "\"") with
               | `String k -> k | _ -> raw_key
             with _ -> raw_key)
          else raw_key
        in
        let j = skip_ws ke in
        if j < n && s.[j] = ':' then begin
          let vs = skip_ws (j + 1) in
          let ve = skip_value vs in
          if List.mem key wanted then acc := (key, String.sub s vs (ve - vs)) :: !acc;
          (* Stop as soon as every wanted field has been seen: the rest of a
             request body is usually a large prompt. *)
          if List.for_all (fun w -> List.mem_assoc w !acc) wanted then done_ := true
          else begin
            let j = skip_ws ve in
            if j < n && s.[j] = ',' then i := skip_ws (j + 1) else done_ := true
          end
        end else done_ := true
      end
    done;
    List.rev !acc
  end

let member key = function
  | `Assoc kvs -> List.assoc_opt key kvs
  | _ -> None

let member_s key = function
  | `Assoc kvs ->
    (match List.assoc_opt key kvs with Some (`String s) -> Some s | _ -> None)
  | _ -> None

let member_i key j =
  match member key j with
  | Some (`Int i) -> Some i
  | Some (`Float f) -> Some (int_of_float f)
  | _ -> None

let member_f key j =
  match member key j with
  | Some (`Int i) -> Some (float_of_int i)
  | Some (`Float f) -> Some f
  | Some (`String s) -> (try Some (float_of_string s) with _ -> None)
  | _ -> None

let member_b key j =
  match member key j with Some (`Bool b) -> Some b | _ -> None

let member_list key j =
  match member key j with Some (`List l) -> l | _ -> []

let ( let* ) = Option.bind

(* ---- files ------------------------------------------------------------ *)

let read_file path =
  let ic = open_in_bin path in
  Fun.protect ~finally:(fun () -> close_in_noerr ic) (fun () ->
      let n = in_channel_length ic in
      really_input_string ic n)

let read_json path ~default =
  if Sys.file_exists path then
    match Yojson.Basic.from_string (read_file path) with
    | j -> j
    | exception _ -> default
  else default

let write_json_atomic path (j : Yojson.Basic.t) =
  let tmp = path ^ ".tmp" in
  let fd = Unix.openfile tmp [Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC] 0o600 in
  let oc = Unix.out_channel_of_descr fd in
  output_string oc (Yojson.Basic.pretty_to_string j);
  output_char oc '\n';
  flush oc;
  Unix.fsync (Unix.descr_of_out_channel oc);
  close_out oc;
  Unix.rename tmp path

let rec mkdir_p path mode =
  if Sys.file_exists path then ()
  else begin
    let parent = Filename.dirname path in
    if parent <> path then mkdir_p parent mode;
    (try Unix.mkdir path mode with Unix.Unix_error (Unix.EEXIST, _, _) -> ())
  end

(* Exclusive advisory lock on [path].lock; runs [f ()] while holding it. *)
let with_lock path f =
  let lp = path ^ ".lock" in
  let fd = Unix.openfile lp [Unix.O_RDWR; Unix.O_CREAT] 0o600 in
  Fun.protect
    ~finally:(fun () -> (try Unix.lockf fd Unix.F_ULOCK 0 with _ -> ()); Unix.close fd)
    (fun () ->
      Unix.lockf fd Unix.F_LOCK 0;
      f ())

let parse_duration s =
  let s = String.trim s in
  let n = String.length s in
  if n < 2 then failwith ("bad duration: " ^ s);
  let unit = s.[n - 1] in
  let num = String.sub s 0 (n - 1) in
  let f = try float_of_string num with _ -> failwith ("bad duration: " ^ s) in
  let mult = match unit with
    | 's' -> 1. | 'm' -> 60. | 'h' -> 3600. | 'd' -> 86400.
    | _ -> failwith ("bad duration: " ^ s)
  in
  f *. mult

(* One /dev/urandom fd per domain: opening the device per call cost ~200us,
   far more than the request's JSON work. Reads are short and blocking; the
   fd is never closed (it lives as long as the domain). *)
let urandom_fd : Unix.file_descr Domain.DLS.key =
  Domain.DLS.new_key (fun () -> Unix.openfile "/dev/urandom" [Unix.O_RDONLY] 0)

let read_urandom n =
  let fd = Domain.DLS.get urandom_fd in
  let buf = Bytes.create n in
  let rec loop off =
    if off < n then
      match Unix.read fd buf off (n - off) with
      | 0 -> failwith "urandom: unexpected EOF"
      | k -> loop (off + k)
      | exception Unix.Unix_error (Unix.EINTR, _, _) -> loop off
  in
  loop 0;
  buf

let random_hex n =
  hex_of_bytes (Bytes.to_string (read_urandom n))

let url_safe_token nbytes =
  let raw = Bytes.to_string (read_urandom nbytes) in
  (* base64url without padding *)
  let tbl = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_" in
  let b = Buffer.create ((nbytes * 4 + 2) / 3) in
  let n = String.length raw in
  let i = ref 0 in
  while !i < n do
    let b0 = Char.code raw.[!i] in
    let b1 = if !i + 1 < n then Char.code raw.[!i + 1] else 0 in
    let b2 = if !i + 2 < n then Char.code raw.[!i + 2] else 0 in
    Buffer.add_char b tbl.[b0 lsr 2];
    Buffer.add_char b tbl.[((b0 land 3) lsl 4) lor (b1 lsr 4)];
    if !i + 1 < n then Buffer.add_char b tbl.[((b1 land 15) lsl 2) lor (b2 lsr 6)];
    if !i + 2 < n then Buffer.add_char b tbl.[b2 land 63];
    i := !i + 3
  done;
  Buffer.contents b

let starts_with ~prefix s =
  String.length s >= String.length prefix
  && String.sub s 0 (String.length prefix) = prefix

let split_on_first ch s =
  match String.index_opt s ch with
  | None -> (s, "")
  | Some i -> (String.sub s 0 i, String.sub s (i + 1) (String.length s - i - 1))

let trim = String.trim
