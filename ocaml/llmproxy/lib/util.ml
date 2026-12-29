(* Small helpers shared by the llmproxy library: hashing, JSON access,
   file locks and atomic JSON files. *)

let hex_of_bytes s =
  let b = Buffer.create (String.length s * 2) in
  String.iter (fun c -> Buffer.add_string b (Printf.sprintf "%02x" (Char.code c))) s;
  Buffer.contents b

let sha256_hex s = Digestif.SHA256.(to_hex (digest_string s))

let now_iso () =
  let now = Unix.time () in
  let t = Unix.localtime now in
  let ut = Unix.gmtime now in
  let to_secs tm =
    tm.Unix.tm_hour * 3600 + tm.Unix.tm_min * 60 + tm.Unix.tm_sec
  in
  let off =
    let a = to_secs t and b = to_secs ut in
    let diff = a - b in
    if diff > 43200 then diff - 86400 else if diff < -43200 then diff + 86400 else diff
  in
  let sign = if off < 0 then '-' else '+' in
  let off = abs off in
  Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02d%c%02d%02d"
    (t.Unix.tm_year + 1900) (t.Unix.tm_mon + 1) t.Unix.tm_mday
    t.Unix.tm_hour t.Unix.tm_min t.Unix.tm_sec sign (off / 3600)
    (off mod 3600 / 60)

(* Canonical JSON: keys sorted, no whitespace. Strings are escaped with
   yojson's own writer so the output matches the Python implementation. *)
let rec_sort = function
  | `Assoc kvs -> `Assoc (List.sort (fun (a, _) (b, _) -> String.compare a b) kvs)
  | v -> v

let canonical_json (j : Yojson.Basic.t) : string =
  let buf = Buffer.create 128 in
  let rec go = function
    | `Assoc kvs ->
      Buffer.add_char buf '{';
      let kvs = List.sort (fun (a, _) (b, _) -> String.compare a b) kvs in
      List.iteri (fun i (k, v) ->
          if i > 0 then Buffer.add_char buf ',';
          Buffer.add_string buf (Yojson.Basic.to_string (`String k));
          Buffer.add_char buf ':';
          go v) kvs;
      Buffer.add_char buf '}'
    | `List xs ->
      Buffer.add_char buf '[';
      List.iteri (fun i v -> if i > 0 then Buffer.add_char buf ','; go v) xs;
      Buffer.add_char buf ']'
    | v -> Buffer.add_string buf (Yojson.Basic.to_string v)
  in
  go j;
  Buffer.contents buf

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

let random_hex n =
  let ic = open_in_bin "/dev/urandom" in
  Fun.protect ~finally:(fun () -> close_in_noerr ic) (fun () ->
      let s = really_input_string ic n in
      hex_of_bytes s)

let url_safe_token nbytes =
  let ic = open_in_bin "/dev/urandom" in
  let raw =
    Fun.protect ~finally:(fun () -> close_in_noerr ic) (fun () ->
        really_input_string ic nbytes)
  in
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
