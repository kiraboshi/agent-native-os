(* Hash-chained JSONL ledger. Same record mechanics as agentctl's Audit:
   seq (1-based position), prev_hash (GENESIS for the first record), hash =
   sha256 of canonical JSON of the record without "hash". Appends take an
   exclusive lock, fsync and never rewrite. *)

let genesis = String.make 64 '0'

let content_hash (rec_ : Yojson.Basic.t) : string =
  let body = match rec_ with
    | `Assoc kvs -> `Assoc (List.filter (fun (k, _) -> k <> "hash") kvs)
    | v -> v
  in
  Util.sha256_hex (Util.canonical_json body)

type t = { path : string }

let create path =
  Util.mkdir_p (Filename.dirname path) 0o700;
  { path }

let records t =
  if not (Sys.file_exists t.path) then []
  else
    let lines = String.split_on_char '\n' (Util.read_file t.path) in
    List.filter_map
      (fun line ->
        let line = String.trim line in
        if line = "" then None
        else
          try Some (Yojson.Basic.from_string line)
          with _ -> Some (`Assoc [("_bad", `String "invalid JSON")]))
      lines

let last (t : t) : int * string =
  let rec last_line = function
    | [] -> ""
    | [l] -> l
    | _ :: rest -> last_line rest
  in
  let lines = List.filter (fun l -> String.trim l <> "") (String.split_on_char '\n' (if Sys.file_exists t.path then Util.read_file t.path else "")) in
  match last_line lines with
  | "" -> (0, genesis)
  | l ->
    let rec_ = Yojson.Basic.from_string l in
    (match Util.member "hash" rec_ with
     | Some (`String h) when h = content_hash rec_ ->
       let seq = match Util.member_i "seq" rec_ with Some s -> s | None -> 0 in
       (seq, h)
     | _ -> failwith ("ledger tail hash mismatch (" ^ t.path ^ "); refusing to append"))

let append (t : t) (event : string) (fields : (string * Yojson.Basic.t) list)
    : Yojson.Basic.t =
  Util.with_lock t.path (fun () ->
      let seq, prev = last t in
      let rec_ =
        `Assoc
          ([("seq", `Int (seq + 1)); ("ts", `String (Util.now_iso ()));
            ("event", `String event)]
           @ fields
           @ [("prev_hash", `String prev)])
      in
      let rec_ = match rec_ with
        | `Assoc kvs -> `Assoc (kvs @ [("hash", `String (content_hash rec_))])
        | v -> v
      in
      let oc =
        open_out_gen [Open_append; Open_creat; Open_binary] 0o600 t.path
      in
      output_string oc (Util.canonical_json rec_);
      output_char oc '\n';
      flush oc;
      Unix.fsync (Unix.descr_of_out_channel oc);
      close_out oc;
      (try Unix.chmod t.path 0o600 with _ -> ());
      rec_)

let verify (t : t) : [ `Ok | `Bad ] * int * string * int option * string option =
  let rec loop n prev = function
    | [] -> (`Ok, n, prev, None, None)
    | rec_ :: rest ->
      let n = n + 1 in
      let bad reason =
        (`Bad, n, prev, (match Util.member_i "seq" rec_ with Some s -> Some s | None -> None), Some reason)
      in
      if Util.member "_bad" rec_ <> None then bad "invalid JSON"
      else
        match Util.member_i "seq" rec_ with
        | Some seq when seq <> n -> bad "seq != position"
        | _ ->
          (match Util.member "prev_hash" rec_ with
           | Some (`String ph) when ph = prev ->
             (match Util.member "hash" rec_ with
              | Some (`String h) when h = content_hash rec_ ->
                loop n h rest
              | _ -> bad "hash mismatch")
           | _ -> bad "prev_hash mismatch")
  in
  loop 0 genesis (records t)
